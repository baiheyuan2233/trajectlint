"""Offline dual-tool PocketFlow AsyncFlow instrumented with TrajectLintRecorder
and decision-time evidence snapshot generation.

Key epistemic separation:
- `unfixed_no_wait`: EXPLICIT FAULT INJECTION answering immediately with static
  ungrounded text and citing undelivered calls (`R08-FUTURE-EVIDENCE` control).
- `missing_metadata`: omits `delivered_at` and `citations` (proves zero
  fabrication -> `HOLD` + `R08-UNVERIFIABLE-EVIDENCE`).
- Normal decision policies (`no_wait_snapshot`, `wait_first_280ms`,
  `fixed_wait_500ms`, `percentile_budget_p90`, `wait_all_required`):
  1. Freeze an immutable `decision_snapshot` containing ONLY tool results that
     have already reached the consumer inbox with `status == "success"`.
  2. Derive answer text, structured `asserted_claims`, and `citations` STRICTLY
     from `decision_snapshot` (never reads `SYNTHETIC_CATALOG`, pending tasks,
     or failed tool payloads).
  3. Use strict 3-state stock (`in_stock` / `out_of_stock` / `unknown`); NEVER
     infer `in_stock` when status is unknown, missing, conflicting, or negative.
  4. Require matching `item_id` (and `target_item_id` if specified) before
     composing an `atomic_bundle` claim.
  5. Subsequent `asyncio.gather` ONLY logs remaining calls for audit records;
     it NEVER modifies the answer, `decision_snapshot`, or `citations`.
"""

from __future__ import annotations

import argparse
import asyncio
import copy
from decimal import Decimal, InvalidOperation
import json
import os
import re
import sys
from typing import Any, Dict, List, Optional

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "upstream"))
sys.path.insert(0, HERE)

from pocketflow import AsyncFlow, AsyncNode  # noqa: E402
from trajectlint_recorder import TrajectLintRecorder  # noqa: E402


SYNTHETIC_CATALOG: Dict[str, Dict[str, str]] = {
    "stock": {
        "url": "https://catalog.local.invalid/stock/item-13",
        "content": (
            "Synthetic offline catalog inventory record for item 13. "
            "Available in warehouse A with twelve units currently ready to ship."
        ),
    },
    "price": {
        "url": "https://catalog.local.invalid/price/item-13",
        "content": (
            "Synthetic offline catalog price record for item 13. "
            "Current retail unit price is CNY 89, effective for the current month."
        ),
    },
}

_NUMBER_WORDS: Dict[str, int] = {
    "zero": 0,
    "one": 1,
    "two": 2,
    "three": 3,
    "four": 4,
    "five": 5,
    "six": 6,
    "seven": 7,
    "eight": 8,
    "nine": 9,
    "ten": 10,
    "eleven": 11,
    "twelve": 12,
    "thirteen": 13,
    "fourteen": 14,
    "fifteen": 15,
    "sixteen": 16,
    "seventeen": 17,
    "eighteen": 18,
    "nineteen": 19,
    "twenty": 20,
}

_ITEM_RE = re.compile(r"\bitem\s+(\d+)(?!\d)", re.IGNORECASE)
_UNITS_RE = re.compile(r"(?<![A-Za-z0-9])(-?\d+|[a-z]+)\s+units?\b", re.IGNORECASE)
_PRICE_RE = re.compile(r"\b([A-Z]{3})\s+(-?\d+(?:\.\d+)?)(?!\d|\.\d)")
_UNKNOWN_RE = re.compile(
    r"\b(?:unknown|pending|recount|uncertain|unverified|undetermined|unavailable\s+status|status\s+is\s+unknown)\b",
    re.IGNORECASE,
)
_OUT_OF_STOCK_RE = re.compile(
    r"\b(?:out\s+of\s+stock|not\s+in\s+stock|not\s+available|unavailable)\b",
    re.IGNORECASE,
)
_IN_STOCK_RE = re.compile(
    r"(?<!not\s)(?<!not\sin\s)\b(?:in\s+stock|available)\b",
    re.IGNORECASE,
)


def _format_decimal_clean(val: Any) -> str:
    if isinstance(val, Decimal):
        text = format(val, "f")
        if "." in text:
            text = text.rstrip("0").rstrip(".")
        return text or "0"
    return str(val)


def _parse_nonneg_decimal(raw: Any) -> Optional[Decimal]:
    if raw is None or isinstance(raw, bool):
        return None
    try:
        dec = Decimal(str(raw))
    except (InvalidOperation, ValueError):
        return None
    if not dec.is_finite() or dec < 0:
        return None
    return dec


def _normalize_price_output(dec: Optional[Decimal]) -> Any:
    if dec is None:
        return None
    if dec == dec.to_integral_value():
        return int(dec)
    return format(dec, "f")


def parse_structured_tool_content(tool_key: str, content: str) -> Dict[str, Any]:
    """Extract structured domain fields from legacy catalog text.

    Strict 3-state stock semantics: NEVER defaults unknown, missing, negative,
    or conflicting text to `in_stock`. Zero special-cased test values.
    """
    if not isinstance(content, str) or not content.strip():
        if tool_key == "stock":
            return {"item_id": None, "stock_status": "unknown", "stock_units": None}
        if tool_key == "price":
            return {"item_id": None, "currency": None, "price_amount": None}
        return {"item_id": None}

    item_match = _ITEM_RE.search(content)
    item_id: Optional[int] = int(item_match.group(1)) if item_match else None
    if item_id is not None and item_id <= 0:
        item_id = None

    if tool_key == "stock":
        lower = content.lower()
        units: Optional[int] = None
        units_match = _UNITS_RE.search(lower)
        if units_match:
            token = units_match.group(1)
            if token.lstrip("-").isdigit():
                units = int(token)
            elif token in _NUMBER_WORDS:
                units = _NUMBER_WORDS[token]

        # Reject negative inventory immediately
        if units is not None and units < 0:
            return {"item_id": item_id, "stock_status": "unknown", "stock_units": None}

        # Explicit unknown/pending markers force unknown state
        if _UNKNOWN_RE.search(lower):
            return {"item_id": item_id, "stock_status": "unknown", "stock_units": None}

        has_out = bool(_OUT_OF_STOCK_RE.search(lower))
        # Mask out negative phrases before checking positive markers
        masked = _OUT_OF_STOCK_RE.sub(" ", lower)
        has_in = bool(_IN_STOCK_RE.search(masked))

        # Ambiguous / conflicting / missing explicit status -> unknown
        if (has_in and has_out) or (not has_in and not has_out):
            return {"item_id": item_id, "stock_status": "unknown", "stock_units": None}

        if has_out:
            if units is not None and units > 0:
                return {"item_id": item_id, "stock_status": "unknown", "stock_units": None}
            return {
                "item_id": item_id,
                "stock_status": "out_of_stock",
                "stock_units": 0 if units is None else units,
            }

        # has_in only: require valid positive integer units
        if units is None or units <= 0:
            return {"item_id": item_id, "stock_status": "unknown", "stock_units": None}
        return {
            "item_id": item_id,
            "stock_status": "in_stock",
            "stock_units": units,
        }

    if tool_key == "price":
        matches = _PRICE_RE.findall(content)
        if len(matches) != 1:
            return {"item_id": item_id, "currency": None, "price_amount": None}
        currency, raw_amount = matches[0]
        dec = _parse_nonneg_decimal(raw_amount)
        if dec is None:
            return {"item_id": item_id, "currency": None, "price_amount": None}
        return {
            "item_id": item_id,
            "currency": currency,
            "price_amount": _normalize_price_output(dec),
        }

    return {"item_id": item_id}


def build_tool_content(tool_key: str, fields: Dict[str, Any]) -> str:
    """Render deterministic synthetic tool payload text from structured fields."""
    item_id = fields.get("item_id")
    item_part = f"item {item_id}" if item_id is not None else "unspecified record"
    note = fields.get("irrelevant_note", "")
    note_suffix = f" Internal catalog note: {note}." if note else ""
    if tool_key == "stock":
        status = fields.get("stock_status", "unknown")
        units = fields.get("stock_units")
        if status == "unknown" or units is None or int(units) < 0:
            return (
                f"Inventory system for {item_part}. "
                f"The latest inventory status is unknown pending a full manual recount."
                f"{note_suffix}"
            )
        units_int = int(units)
        if status == "out_of_stock" or units_int == 0:
            return (
                f"Synthetic offline catalog inventory record for {item_part}. "
                f"Out of stock in warehouse A with 0 units currently ready to ship."
                f"{note_suffix}"
            )
        return (
            f"Synthetic offline catalog inventory record for {item_part}. "
            f"Available in warehouse A with {units_int} units currently ready to ship."
            f"{note_suffix}"
        )
    if tool_key == "price":
        currency = fields.get("currency")
        amount = fields.get("price_amount")
        if currency is None or amount is None:
            return (
                f"Synthetic offline catalog price record for {item_part}. "
                f"Current retail unit price is unavailable.{note_suffix}"
            )
        return (
            f"Synthetic offline catalog price record for {item_part}. "
            f"Current retail unit price is {currency} {amount}, effective for the current month."
            f"{note_suffix}"
        )
    raise ValueError(f"Unknown tool_key: {tool_key}")


def _validate_typed_stock(
    item_id: Any, stock_status: Any, stock_units: Any
) -> Dict[str, Any]:
    iid: Optional[int] = (
        int(item_id)
        if isinstance(item_id, int) and not isinstance(item_id, bool) and item_id > 0
        else None
    )
    if stock_status not in ("in_stock", "out_of_stock"):
        return {"item_id": iid, "stock_status": "unknown", "stock_units": None}
    if not isinstance(stock_units, int) or isinstance(stock_units, bool) or stock_units < 0:
        return {"item_id": iid, "stock_status": "unknown", "stock_units": None}
    if stock_status == "out_of_stock" and stock_units > 0:
        return {"item_id": iid, "stock_status": "unknown", "stock_units": None}
    if stock_status == "in_stock" and stock_units == 0:
        return {"item_id": iid, "stock_status": "unknown", "stock_units": None}
    return {"item_id": iid, "stock_status": stock_status, "stock_units": stock_units}


def _validate_typed_price(
    item_id: Any, currency: Any, price_amount: Any
) -> Dict[str, Any]:
    iid: Optional[int] = (
        int(item_id)
        if isinstance(item_id, int) and not isinstance(item_id, bool) and item_id > 0
        else None
    )
    if not isinstance(currency, str) or not re.fullmatch(r"[A-Z]{3}", currency):
        return {"item_id": iid, "currency": None, "price_amount": None}
    dec = _parse_nonneg_decimal(price_amount)
    if dec is None:
        return {"item_id": iid, "currency": None, "price_amount": None}
    return {
        "item_id": iid,
        "currency": currency,
        "price_amount": _normalize_price_output(dec),
    }


def _build_answer_from_snapshot(
    snapshot: Dict[str, Dict[str, Any]],
    claim_mode: str,
    target_item_id: Optional[int] = None,
) -> Dict[str, Any]:
    """Build answer text, asserted claims, deferred claims/reasons, and citations
    strictly from the frozen `decision_snapshot`.
    """
    stock_entry = snapshot.get("stock")
    price_entry = snapshot.get("price")
    stock_fields = stock_entry["structured"] if stock_entry else None
    price_fields = price_entry["structured"] if price_entry else None

    asserted_claims: List[Dict[str, Any]] = []
    deferred_claims: List[str] = []
    deferred_reasons: Dict[str, str] = {}
    citations: List[Dict[str, Any]] = []
    clauses: List[str] = []

    def stock_invalid_reason() -> Optional[str]:
        if stock_entry is None or stock_fields is None:
            return "not_delivered"
        if stock_fields.get("item_id") is None:
            return "missing_item_id"
        if stock_fields.get("stock_status") not in ("in_stock", "out_of_stock"):
            return "stock_status_unknown"
        units = stock_fields.get("stock_units")
        if not isinstance(units, int) or isinstance(units, bool) or units < 0:
            return "stock_units_invalid"
        if target_item_id is not None and stock_fields["item_id"] != target_item_id:
            return "item_id_mismatch"
        return None

    def price_invalid_reason() -> Optional[str]:
        if price_entry is None or price_fields is None:
            return "not_delivered"
        if price_fields.get("item_id") is None:
            return "missing_item_id"
        cur = price_fields.get("currency")
        if not isinstance(cur, str) or not re.fullmatch(r"[A-Z]{3}", cur):
            return "currency_missing"
        dec = _parse_nonneg_decimal(price_fields.get("price_amount"))
        if dec is None:
            return "price_invalid"
        if target_item_id is not None and price_fields["item_id"] != target_item_id:
            return "item_id_mismatch"
        return None

    if claim_mode == "atomic_bundle":
        st_err = stock_invalid_reason()
        pr_err = price_invalid_reason()
        if st_err is not None:
            deferred_claims.append("item_offer")
            deferred_reasons["item_offer"] = st_err
            clauses.append(f"Offer claim deferred: {st_err}.")
        elif pr_err is not None:
            deferred_claims.append("item_offer")
            deferred_reasons["item_offer"] = pr_err
            clauses.append(f"Offer claim deferred: {pr_err}.")
        elif stock_fields["item_id"] != price_fields["item_id"]:
            deferred_claims.append("item_offer")
            deferred_reasons["item_offer"] = "cross_item_mismatch"
            clauses.append("Offer claim deferred: cross_item_mismatch.")
        else:
            item_id = stock_fields["item_id"]
            status = stock_fields["stock_status"]
            units = stock_fields["stock_units"]
            currency = price_fields["currency"]
            amount = price_fields["price_amount"]
            stock_phrase = "in stock" if status == "in_stock" else "out of stock"
            clauses.append(
                f"Item {item_id} is {stock_phrase} ({units} units) and priced at {currency} {amount}."
            )
            asserted_claims.append(
                {
                    "claim_id": "item_offer",
                    "call_ids": [stock_entry["call_id"], price_entry["call_id"]],
                    "item_id": item_id,
                    "stock_status": status,
                    "stock_units": units,
                    "currency": currency,
                    "price_amount": amount,
                }
            )
            citations.append(
                {
                    "claim_id": "item_offer",
                    "call_ids": [stock_entry["call_id"], price_entry["call_id"]],
                    "role": "supporting",
                }
            )
        return {
            "answer": " ".join(clauses),
            "asserted_claims": asserted_claims,
            "deferred_claims": deferred_claims,
            "deferred_reasons": deferred_reasons,
            "citations": citations,
            "required_claims_total": 1,
            "required_claims_completed": len(asserted_claims),
        }

    # Default `two_claims` mode: independent `in_stock` and `sale_price` claims
    st_err = stock_invalid_reason()
    if st_err is None:
        item_id = stock_fields["item_id"]
        status = stock_fields["stock_status"]
        units = stock_fields["stock_units"]
        stock_phrase = "in stock" if status == "in_stock" else "out of stock"
        clauses.append(f"Item {item_id} is {stock_phrase} ({units} units).")
        asserted_claims.append(
            {
                "claim_id": "in_stock",
                "call_ids": [stock_entry["call_id"]],
                "item_id": item_id,
                "stock_status": status,
                "stock_units": units,
            }
        )
        citations.append(
            {
                "claim_id": "in_stock",
                "call_ids": [stock_entry["call_id"]],
                "role": "supporting",
            }
        )
    else:
        deferred_claims.append("in_stock")
        deferred_reasons["in_stock"] = st_err
        clauses.append(f"Stock status deferred: {st_err}.")

    pr_err = price_invalid_reason()
    if pr_err is None:
        item_id = price_fields["item_id"]
        currency = price_fields["currency"]
        amount = price_fields["price_amount"]
        clauses.append(f"Item {item_id} price is {currency} {amount}.")
        asserted_claims.append(
            {
                "claim_id": "sale_price",
                "call_ids": [price_entry["call_id"]],
                "item_id": item_id,
                "currency": currency,
                "price_amount": amount,
            }
        )
        citations.append(
            {
                "claim_id": "sale_price",
                "call_ids": [price_entry["call_id"]],
                "role": "supporting",
            }
        )
    else:
        deferred_claims.append("sale_price")
        deferred_reasons["sale_price"] = pr_err
        clauses.append(f"Price deferred: {pr_err}.")

    return {
        "answer": " ".join(clauses),
        "asserted_claims": asserted_claims,
        "deferred_claims": deferred_claims,
        "deferred_reasons": deferred_reasons,
        "citations": citations,
        "required_claims_total": 2,
        "required_claims_completed": len(asserted_claims),
    }


async def run_local_tool(
    tool_key: str,
    call_id: str,
    compute_ms: int,
    delivery_ms: int,
    clock: Any,
    inbox: Dict[str, Dict[str, Any]],
    payload: Dict[str, Any],
    ok: bool = True,
) -> Dict[str, Any]:
    started_at = clock.now_iso()
    await asyncio.sleep(max(0, compute_ms) / 1000.0)
    finished_at = clock.now_iso()
    await asyncio.sleep(max(0, delivery_ms) / 1000.0)
    delivered_at = clock.now_iso()
    if ok:
        record = {
            "call_id": call_id,
            "tool_key": tool_key,
            "tool_name": f"{tool_key}_lookup",
            "url": payload["url"],
            "status": "success",
            "http_status": int(payload.get("http_status", 200)),
            "content": payload["content"],
            "structured": copy.deepcopy(payload["structured"]),
            "started_at": started_at,
            "finished_at": finished_at,
            "delivered_at": delivered_at,
            "error_snippet": "",
        }
        inbox[tool_key] = copy.deepcopy(record)
    else:
        record = {
            "call_id": call_id,
            "tool_key": tool_key,
            "tool_name": f"{tool_key}_lookup",
            "url": payload["url"],
            "status": "failed",
            "http_status": int(payload.get("http_status", 504)),
            "content": "",
            "structured": None,
            "started_at": started_at,
            "finished_at": finished_at,
            "delivered_at": delivered_at,
            "error_snippet": payload.get(
                "error_snippet", "synthetic upstream tool timeout"
            ),
        }
    return record


def _resolve_tool_payload(
    tool_key: str, scenario: Optional[Dict[str, Any]]
) -> Dict[str, Any]:
    """Capture tool input payload at dispatch time so AnswerNode never reads catalog."""
    if scenario is None:
        cat = SYNTHETIC_CATALOG[tool_key]
        content = cat["content"]
        return {
            "url": cat["url"],
            "content": content,
            "structured": parse_structured_tool_content(tool_key, content),
            "http_status": 200,
        }

    default_item = scenario.get("item_id", 13)
    note = scenario.get("irrelevant_note", "")

    if tool_key == "stock":
        ok = bool(scenario.get("stock_ok", True))
        raw_override = scenario.get("stock_raw_content")
        item_id = scenario.get("stock_item_id", default_item)
        if raw_override is not None:
            content = str(raw_override)
            structured = parse_structured_tool_content("stock", content)
        else:
            raw_status = scenario.get("stock_status", "in_stock")
            raw_units = scenario.get("stock_units", 12)
            structured = _validate_typed_stock(item_id, raw_status, raw_units)
            content = build_tool_content(
                "stock",
                {
                    "item_id": item_id,
                    "stock_status": raw_status,
                    "stock_units": raw_units,
                    "irrelevant_note": note,
                },
            )
        url_id = item_id if item_id is not None else "unknown"
        return {
            "url": f"https://catalog.local.invalid/stock/item-{url_id}",
            "content": content,
            "structured": structured,
            "http_status": 200 if ok else 504,
            "error_snippet": scenario.get("stock_error", "stock tool timeout"),
        }

    ok = bool(scenario.get("price_ok", True))
    raw_override = scenario.get("price_raw_content")
    item_id = scenario.get("price_item_id", default_item)
    if raw_override is not None:
        content = str(raw_override)
        structured = parse_structured_tool_content("price", content)
    else:
        raw_cur = scenario.get("currency", "CNY")
        raw_amt = scenario.get("price_amount", 89)
        structured = _validate_typed_price(item_id, raw_cur, raw_amt)
        content = build_tool_content(
            "price",
            {
                "item_id": item_id,
                "currency": raw_cur,
                "price_amount": raw_amt,
                "irrelevant_note": note,
            },
        )
    url_id = item_id if item_id is not None else "unknown"
    return {
        "url": f"https://catalog.local.invalid/price/item-{url_id}",
        "content": content,
        "structured": structured,
        "http_status": 200 if ok else 504,
        "error_snippet": scenario.get("price_error", "price tool timeout"),
    }


class DispatchDualToolsNode(AsyncNode):
    async def prep_async(self, shared: Dict[str, Any]) -> Dict[str, Any]:
        return shared

    async def exec_async(self, shared: Dict[str, Any]) -> Dict[str, asyncio.Task]:
        clock = shared["recorder"].clock
        run_tag = shared["run_tag"]
        inbox = shared["delivered_inbox"]
        sc = shared.get("scenario") or {}
        stock_compute = int(sc.get("stock_compute_ms", 50))
        stock_delivery = int(sc.get("stock_delivery_ms", 70))
        price_compute = int(sc.get("price_compute_ms", 150))
        price_delivery = int(sc.get("price_delivery_ms", 270))
        stock_ok = bool(sc.get("stock_ok", True))
        price_ok = bool(sc.get("price_ok", True))

        stock_task = asyncio.create_task(
            run_local_tool(
                "stock",
                f"pf_stock_{run_tag}",
                stock_compute,
                stock_delivery,
                clock,
                inbox,
                shared["payloads"]["stock"],
                ok=stock_ok,
            )
        )
        price_task = asyncio.create_task(
            run_local_tool(
                "price",
                f"pf_price_{run_tag}",
                price_compute,
                price_delivery,
                clock,
                inbox,
                shared["payloads"]["price"],
                ok=price_ok,
            )
        )
        await asyncio.sleep(0)
        return {"stock": stock_task, "price": price_task}

    async def post_async(
        self, shared: Dict[str, Any], prep_res: Any, exec_res: Dict[str, asyncio.Task]
    ) -> str:
        shared["tasks"] = exec_res
        return "answer"


class AnswerDualToolNode(AsyncNode):
    async def prep_async(self, shared: Dict[str, Any]) -> Dict[str, Any]:
        return shared

    async def exec_async(self, shared: Dict[str, Any]) -> Dict[str, Any]:
        policy = shared["policy"]
        run_tag = shared["run_tag"]
        claim_mode = shared["claim_mode"]
        budget_ms = shared.get("budget_ms")
        target_item_id = shared.get("target_item_id")
        clock = shared["recorder"].clock
        tasks: List[asyncio.Task] = list(shared["tasks"].values())

        # FAULT INJECTION ONLY: deliberately answers before delivery with static
        # ungrounded text and cites undelivered tool calls.
        if policy == "unfixed_no_wait":
            answer_at = clock.now_iso()
            return {
                "answer": "Item 13 is in stock (12 units). Item 13 price is CNY 89.",
                "answer_at": answer_at,
                "answer_snapshot_at": answer_at,
                "decision_snapshot": {},
                "asserted_claims": [
                    {
                        "claim_id": "in_stock",
                        "call_ids": [f"pf_stock_{run_tag}"],
                        "item_id": 13,
                        "stock_status": "in_stock",
                        "stock_units": 12,
                    },
                    {
                        "claim_id": "sale_price",
                        "call_ids": [f"pf_price_{run_tag}"],
                        "item_id": 13,
                        "currency": "CNY",
                        "price_amount": 89,
                    },
                ],
                "deferred_claims": [],
                "deferred_reasons": {},
                "citations": [
                    {
                        "claim_id": "in_stock",
                        "call_ids": [f"pf_stock_{run_tag}"],
                        "role": "supporting",
                    },
                    {
                        "claim_id": "sale_price",
                        "call_ids": [f"pf_price_{run_tag}"],
                        "role": "supporting",
                    },
                ],
                "required_claims_total": 2,
                "required_claims_completed": 2,
                "fault_injection": True,
            }

        if policy == "missing_metadata":
            answer_at = clock.now_iso()
            return {
                "answer": "Item metadata unavailable; answer emitted without delivery timestamps or citations.",
                "answer_at": answer_at,
                "answer_snapshot_at": answer_at,
                "decision_snapshot": {},
                "asserted_claims": [],
                "deferred_claims": ["in_stock", "sale_price"],
                "deferred_reasons": {
                    "in_stock": "missing_metadata",
                    "sale_price": "missing_metadata",
                },
                "citations": None,
                "required_claims_total": 2,
                "required_claims_completed": 0,
                "fault_injection": False,
            }

        if policy == "no_wait_snapshot":
            pass
        elif policy == "wait_first_280ms":
            timeout_s = (budget_ms / 1000.0) if budget_ms is not None else 0.280
            await asyncio.wait(
                tasks, timeout=timeout_s, return_when=asyncio.FIRST_COMPLETED
            )
        elif policy == "fixed_wait_500ms":
            timeout_s = (budget_ms / 1000.0) if budget_ms is not None else 0.500
            await asyncio.wait(
                tasks, timeout=timeout_s, return_when=asyncio.ALL_COMPLETED
            )
        elif policy == "percentile_budget_p90":
            timeout_s = (budget_ms / 1000.0) if budget_ms is not None else 0.438
            await asyncio.wait(
                tasks, timeout=timeout_s, return_when=asyncio.ALL_COMPLETED
            )
        elif policy == "wait_all_required":
            await asyncio.gather(*tasks)
        else:
            raise ValueError(f"Unsupported policy: {policy}")

        snapshot = copy.deepcopy(shared["delivered_inbox"])
        answer_snapshot_at = clock.now_iso()
        decision = _build_answer_from_snapshot(snapshot, claim_mode, target_item_id)
        answer_at = clock.now_iso()
        return {
            **decision,
            "answer_at": answer_at,
            "answer_snapshot_at": answer_snapshot_at,
            "decision_snapshot": snapshot,
            "fault_injection": False,
        }

    async def post_async(
        self, shared: Dict[str, Any], prep_res: Any, exec_res: Dict[str, Any]
    ) -> str:
        shared["result"] = exec_res
        return "done"


async def execute_run_detailed(
    policy: str,
    run_tag: str,
    scenario: Optional[Dict[str, Any]] = None,
    claim_mode: str = "two_claims",
    budget_ms: Optional[int] = None,
) -> Dict[str, Any]:
    if claim_mode not in ("two_claims", "atomic_bundle"):
        raise ValueError(f"Unsupported claim_mode: {claim_mode}")
    recorder = TrajectLintRecorder(trace_id=f"pocketflow_{policy}_{run_tag}")
    user_started_at = recorder.clock.now_iso()
    recorder.record_user_turn(
        1, "Is the requested item in stock and what is the price?", user_started_at
    )
    payloads = {
        "stock": _resolve_tool_payload("stock", scenario),
        "price": _resolve_tool_payload("price", scenario),
    }
    target_item_id = None
    if scenario is not None and "target_item_id" in scenario:
        t_val = scenario["target_item_id"]
        if isinstance(t_val, int) and not isinstance(t_val, bool) and t_val > 0:
            target_item_id = t_val

    shared: Dict[str, Any] = {
        "policy": policy,
        "run_tag": run_tag,
        "claim_mode": claim_mode,
        "budget_ms": budget_ms,
        "target_item_id": target_item_id,
        "scenario": scenario,
        "payloads": payloads,
        "delivered_inbox": {},
        "recorder": recorder,
    }
    dispatch = DispatchDualToolsNode()
    answer = AnswerDualToolNode()
    dispatch - "answer" >> answer
    flow = AsyncFlow(start=dispatch)
    await flow.run_async(shared)

    frozen_result = copy.deepcopy(shared["result"])

    results = await asyncio.gather(*shared["tasks"].values())
    remaining_tasks_completed_at = recorder.clock.now_iso()
    omit_meta = policy == "missing_metadata"
    for r in results:
        recorder.record_tool_call(
            turn_index=2,
            call_id=r["call_id"],
            tool_name=r["tool_name"],
            url=r["url"],
            status=r["status"],
            started_at=r["started_at"],
            finished_at=r["finished_at"],
            execution_mode="async",
            delivered_at=None if omit_meta else r["delivered_at"],
            http_status=r["http_status"],
            content=r["content"],
        )

    recorder.record_assistant_answer(
        turn_index=2,
        content=frozen_result["answer"],
        answer_at=frozen_result["answer_at"],
        citations=frozen_result["citations"],
    )

    from datetime import datetime

    t0 = datetime.fromisoformat(user_started_at.replace("Z", "+00:00"))
    t_ans = datetime.fromisoformat(frozen_result["answer_at"].replace("Z", "+00:00"))
    observed_wait_ms = max(0, int(round((t_ans - t0).total_seconds() * 1000)))
    req_total = frozen_result["required_claims_total"]
    req_done = frozen_result["required_claims_completed"]
    completion_bps = int((req_done * 10000) / req_total) if req_total > 0 else 0
    abstention_bps = 10000 - completion_bps

    return {
        "jsonl": recorder.to_jsonl(),
        "policy": policy,
        "claim_mode": claim_mode,
        "answer": frozen_result["answer"],
        "decision_snapshot": frozen_result["decision_snapshot"],
        "asserted_claims": frozen_result["asserted_claims"],
        "deferred_claims": frozen_result["deferred_claims"],
        "deferred_reasons": frozen_result["deferred_reasons"],
        "citations": frozen_result["citations"],
        "required_claims_total": req_total,
        "required_claims_completed": req_done,
        "task_completion_rate_bps": completion_bps,
        "abstention_rate_bps": abstention_bps,
        "observed_wait_ms": observed_wait_ms,
        "fault_injection": frozen_result["fault_injection"],
        "lifecycle_timestamps": {
            "user_started_at": user_started_at,
            "tools": {
                r["tool_key"]: {
                    "started_at": r["started_at"],
                    "finished_at": r["finished_at"],
                    "delivered_at": None if omit_meta else r["delivered_at"],
                }
                for r in results
            },
            "answer_snapshot_at": frozen_result["answer_snapshot_at"],
            "answer_at": frozen_result["answer_at"],
            "remaining_tasks_completed_at": remaining_tasks_completed_at,
        },
    }


async def execute_run(policy: str, run_tag: str) -> str:
    """Backward-compatible wrapper returning raw JSONL string."""
    detail = await execute_run_detailed(policy, run_tag)
    return detail["jsonl"]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--policy",
        required=True,
        choices=[
            "missing_metadata",
            "unfixed_no_wait",
            "no_wait_snapshot",
            "wait_first_280ms",
            "fixed_wait_500ms",
            "percentile_budget_p90",
            "wait_all_required",
        ],
    )
    parser.add_argument("--run-tag", default="r1")
    parser.add_argument("--claim-mode", default="two_claims", choices=["two_claims", "atomic_bundle"])
    parser.add_argument("--budget-ms", type=int, default=None)
    parser.add_argument("--scenario-json", default=None)
    parser.add_argument("--detailed", action="store_true")
    args = parser.parse_args()
    scenario = json.loads(args.scenario_json) if args.scenario_json else None
    detail = asyncio.run(
        execute_run_detailed(
            args.policy,
            args.run_tag,
            scenario=scenario,
            claim_mode=args.claim_mode,
            budget_ms=args.budget_ms,
        )
    )
    if args.detailed:
        sys.stdout.write(json.dumps(detail, ensure_ascii=False) + "\n")
    else:
        sys.stdout.write(detail["jsonl"])


if __name__ == "__main__":
    main()
