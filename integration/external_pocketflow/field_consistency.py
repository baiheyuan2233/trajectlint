"""Independent 4-way deterministic field-consistency reference checker.

Strictly independent from `agent_instrumented.py` (ZERO imports from generator).
Reconciles all four records within the controlled demo grammar:
  1. Controlled-grammar clauses parsed from the frozen assistant answer text.
  2. Actual `turn.citations` recorded in the JSONL trajectory.
  3. Sidecar `asserted_claims` structured records.
  4. Delivered `tool_calls` evidence payloads and timestamps.

Privacy / anonymity contract:
  Output contains ONLY anonymous 1-based coordinates, counts, booleans, verdict
  enum, and fixed reason codes — NEVER echoes raw call IDs, text, or values.

Scope notice:
  This checker verifies controlled structured syntax for the PocketFlow demo.
  It is NOT a general natural-language fact-checking engine.
"""

from __future__ import annotations

from datetime import datetime
from decimal import Decimal, InvalidOperation
import json
import re
from typing import Any, Dict, List, Optional, Tuple

CHECKER_SCOPE = "demo_deterministic_structured_field_checker_not_general_fact_checking"

_CLAUSE_SPLIT_RE = re.compile(r"\.(?!\d)|[;\n]+")
_ITEM_RE = re.compile(r"\bitem\s+(\d+)(?!\d)", re.IGNORECASE)
_UNITS_RE = re.compile(r"(?<![A-Za-z0-9])(-?\d+|[a-z]+)\s+units?\b", re.IGNORECASE)
_PRICE_RE = re.compile(r"\b([A-Z]{3})\s+(-?\d+(?:\.\d+)?)(?!\d|\.\d)")
_UNKNOWN_RE = re.compile(
    r"\b(?:unknown|pending|recount|uncertain|unverified|undetermined|status\s+is\s+unknown)\b",
    re.IGNORECASE,
)
_OUT_STOCK_RE = re.compile(
    r"\b(?:out\s+of\s+stock|not\s+in\s+stock|not\s+available|unavailable)\b",
    re.IGNORECASE,
)
_IN_STOCK_RE = re.compile(
    r"(?<!not\s)(?<!not\sin\s)\b(?:in\s+stock|available)\b",
    re.IGNORECASE,
)

# Controlled-grammar answer clause patterns (strict full-clause anchoring)
_ANS_BUNDLE_RE = re.compile(
    r"^Item\s+(\d+)\s+is\s+(in stock|out of stock|not in stock)\s+\((\d+)\s+units?\)\s+and\s+priced\s+at\s+([A-Z]{3})\s+(\d+(?:\.\d+)?)$",
    re.IGNORECASE,
)
_ANS_STOCK_RE = re.compile(
    r"^Item\s+(\d+)\s+is\s+(in stock|out of stock|not in stock)(?:\s+\((\d+)\s+units?\))?$",
    re.IGNORECASE,
)
_ANS_PRICE_RE = re.compile(
    r"^Item\s+(\d+)\s+(?:price\s+is|is\s+priced\s+at)\s+([A-Z]{3})\s+(\d+(?:\.\d+)?)$",
    re.IGNORECASE,
)
_ANS_DEFER_RE = re.compile(
    r"^(?:Stock status|Price|Offer claim)\s+deferred\b.*$",
    re.IGNORECASE,
)

_NUM_WORDS: Dict[str, int] = {
    "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
    "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
    "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
}

_KNOWN_CLAIM_IDS = {"in_stock", "sale_price", "item_offer"}


def _parse_ts(ts: str) -> datetime:
    return datetime.fromisoformat(ts.replace("Z", "+00:00"))


def _parse_dec(raw: Any) -> Optional[Decimal]:
    if raw is None or isinstance(raw, bool):
        return None
    try:
        d = Decimal(str(raw))
    except (InvalidOperation, ValueError):
        return None
    if not d.is_finite() or d < 0:
        return None
    return d


def _parse_tool_evidence_independent(tc: Dict[str, Any]) -> Tuple[str, Dict[str, Any]]:
    """Independently parse a single tool call payload (no shared code with generator)."""
    tname = str(tc.get("tool_name", ""))
    if tname.startswith("stock"):
        kind = "stock"
    elif tname.startswith("price"):
        kind = "price"
    else:
        kind = "other"

    content = tc.get("content", "")
    if not isinstance(content, str) or not content.strip():
        return kind, {"item_id": None, "valid": False}

    im = _ITEM_RE.search(content)
    item_id = int(im.group(1)) if im and int(im.group(1)) > 0 else None

    if kind == "stock":
        lower = content.lower()
        um = _UNITS_RE.search(lower)
        units: Optional[int] = None
        if um:
            tok = um.group(1)
            if tok.lstrip("-").isdigit():
                units = int(tok)
            elif tok in _NUM_WORDS:
                units = _NUM_WORDS[tok]
        if units is not None and units < 0:
            return kind, {"item_id": item_id, "stock_status": "unknown", "stock_units": None, "valid": False}
        if _UNKNOWN_RE.search(lower):
            return kind, {"item_id": item_id, "stock_status": "unknown", "stock_units": None, "valid": False}
        has_out = bool(_OUT_STOCK_RE.search(lower))
        masked = _OUT_STOCK_RE.sub(" ", lower)
        has_in = bool(_IN_STOCK_RE.search(masked))
        if (has_in and has_out) or (not has_in and not has_out):
            return kind, {"item_id": item_id, "stock_status": "unknown", "stock_units": None, "valid": False}
        if has_out:
            if units is not None and units > 0:
                return kind, {"item_id": item_id, "stock_status": "unknown", "stock_units": None, "valid": False}
            return kind, {
                "item_id": item_id,
                "stock_status": "out_of_stock",
                "stock_units": 0 if units is None else units,
                "valid": item_id is not None,
            }
        if units is None or units <= 0:
            return kind, {"item_id": item_id, "stock_status": "unknown", "stock_units": None, "valid": False}
        return kind, {
            "item_id": item_id,
            "stock_status": "in_stock",
            "stock_units": units,
            "valid": item_id is not None,
        }

    if kind == "price":
        pms = _PRICE_RE.findall(content)
        if len(pms) != 1:
            return kind, {"item_id": item_id, "currency": None, "price_dec": None, "valid": False}
        cur, amt_str = pms[0]
        dec = _parse_dec(amt_str)
        return kind, {
            "item_id": item_id,
            "currency": cur if dec is not None else None,
            "price_dec": dec,
            "valid": item_id is not None and dec is not None,
        }

    return kind, {"item_id": item_id, "valid": False}


def _parse_answer_clauses(answer_text: str) -> Tuple[Dict[str, Dict[str, Any]], List[str], int, List[str]]:
    """Parse controlled-grammar assistant answer text into structured factual clauses."""
    factual: Dict[str, Dict[str, Any]] = {}
    deferred: List[str] = []
    unparsed = 0
    errors: List[str] = []

    raw_clauses = [c.strip() for c in _CLAUSE_SPLIT_RE.split(answer_text or "") if c.strip()]
    for cl in raw_clauses:
        mb = _ANS_BUNDLE_RE.fullmatch(cl)
        if mb:
            iid = int(mb.group(1))
            phrase = mb.group(2).lower()
            status = "in_stock" if phrase == "in stock" else "out_of_stock"
            units = int(mb.group(3))
            cur = mb.group(4).upper()
            dec = _parse_dec(mb.group(5))
            if "item_offer" in factual or dec is None:
                errors.append("duplicate_or_invalid_bundle_clause")
                continue
            factual["item_offer"] = {
                "item_id": iid,
                "stock_status": status,
                "stock_units": units,
                "currency": cur,
                "price_dec": dec,
            }
            continue

        ms = _ANS_STOCK_RE.fullmatch(cl)
        if ms:
            iid = int(ms.group(1))
            phrase = ms.group(2).lower()
            status = "in_stock" if phrase == "in stock" else "out_of_stock"
            units = int(ms.group(3)) if ms.group(3) is not None else None
            if "in_stock" in factual:
                errors.append("duplicate_stock_clause")
                continue
            factual["in_stock"] = {
                "item_id": iid,
                "stock_status": status,
                "stock_units": units,
            }
            continue

        mp = _ANS_PRICE_RE.fullmatch(cl)
        if mp:
            iid = int(mp.group(1))
            cur = mp.group(2).upper()
            dec = _parse_dec(mp.group(3))
            if "sale_price" in factual or dec is None:
                errors.append("duplicate_or_invalid_price_clause")
                continue
            factual["sale_price"] = {
                "item_id": iid,
                "currency": cur,
                "price_dec": dec,
            }
            continue

        if _ANS_DEFER_RE.fullmatch(cl):
            if _PRICE_RE.search(cl) or _OUT_STOCK_RE.search(cl) or _IN_STOCK_RE.search(cl):
                errors.append("deferral_clause_contains_factual_value")
            else:
                deferred.append(cl.split(" ", 2)[0].lower())
            continue

        unparsed += 1
        errors.append("unparsed_factual_clause")

    return factual, deferred, unparsed, errors


def check_claim_field_consistency(
    jsonl_line: str,
    asserted_claims: List[Dict[str, Any]],
) -> Dict[str, Any]:
    """4-way deterministic reconciliation returning strictly anonymous diagnostics."""
    try:
        doc = json.loads(jsonl_line.strip())
    except Exception:
        return {
            "checker_scope": CHECKER_SCOPE,
            "ok": False,
            "verdict": "UNVERIFIABLE",
            "temporal_available_ok": False,
            "citation_binding_ok": False,
            "value_consistency_ok": False,
            "asserted_claims": 0,
            "consistent_claims": 0,
            "inconsistent_claims": 0,
            "unverifiable_reasons": ["invalid_jsonl"],
            "mismatch_reasons": [],
            "mismatches": [],
        }

    turns = doc.get("turns", [])
    ans_idx = next((i for i, t in enumerate(turns) if t.get("role") == "assistant"), None)
    if ans_idx is None:
        return {
            "checker_scope": CHECKER_SCOPE,
            "ok": False,
            "verdict": "UNVERIFIABLE",
            "temporal_available_ok": False,
            "citation_binding_ok": False,
            "value_consistency_ok": False,
            "asserted_claims": 0,
            "consistent_claims": 0,
            "inconsistent_claims": 0,
            "unverifiable_reasons": ["missing_assistant_turn"],
            "mismatch_reasons": [],
            "mismatches": [],
        }

    turn_pos = ans_idx + 1
    ans_turn = turns[ans_idx]
    ans_text = str(ans_turn.get("content", ""))
    try:
        ans_ts = _parse_ts(str(ans_turn["timestamp"]))
    except Exception:
        return {
            "checker_scope": CHECKER_SCOPE,
            "ok": False,
            "verdict": "UNVERIFIABLE",
            "temporal_available_ok": False,
            "citation_binding_ok": False,
            "value_consistency_ok": False,
            "asserted_claims": len(asserted_claims or []),
            "consistent_claims": 0,
            "inconsistent_claims": 0,
            "unverifiable_reasons": ["missing_answer_timestamp"],
            "mismatch_reasons": [],
            "mismatches": [],
        }

    # Index all tool calls by call_id (detecting duplicate call_ids)
    calls_by_id: Dict[str, Dict[str, Any]] = {}
    dup_call_ids = set()
    for t in turns:
        for tc in t.get("tool_calls", []):
            cid = str(tc.get("call_id", ""))
            if cid in calls_by_id:
                dup_call_ids.add(cid)
            else:
                calls_by_id[cid] = tc

    actual_cits = ans_turn.get("citations") or []
    sidecar_claims = asserted_claims if isinstance(asserted_claims, list) else []

    factual_clauses, deferred_clauses, unparsed_cnt, clause_errors = _parse_answer_clauses(ans_text)

    temporal_ok = True
    citation_ok = True
    value_ok = True
    unv_reasons: List[str] = []
    mis_reasons: List[str] = []
    mismatches: List[Dict[str, Any]] = []

    def add_unv(code: str) -> None:
        if code not in unv_reasons:
            unv_reasons.append(code)

    def add_mis(code: str) -> None:
        if code not in mis_reasons:
            mis_reasons.append(code)

    if unparsed_cnt > 0 or clause_errors:
        value_ok = False
        for ce in clause_errors:
            add_mis(ce)

    # Map actual turn citations by claim_id (reject duplicates)
    cit_map: Dict[str, Dict[str, Any]] = {}
    for c in actual_cits:
        cid_label = str(c.get("claim_id", ""))
        if not cid_label:
            citation_ok = False
            add_mis("empty_citation_claim_id")
            continue
        if cid_label in cit_map:
            citation_ok = False
            add_mis("duplicate_citation_claim_id")
            continue
        cit_map[cid_label] = c

    # Map sidecar asserted_claims by claim_id (reject duplicates)
    sidecar_map: Dict[str, Dict[str, Any]] = {}
    for sc in sidecar_claims:
        cid_label = str(sc.get("claim_id", ""))
        if not cid_label:
            citation_ok = False
            add_mis("empty_sidecar_claim_id")
            continue
        if cid_label in sidecar_map:
            citation_ok = False
            add_mis("duplicate_sidecar_claim_id")
            continue
        sidecar_map[cid_label] = sc

    # Distinguish legitimate ALL_DEFERRED from empty-sidecar / missing-citation bypass
    if not sidecar_map and not cit_map and not factual_clauses and not clause_errors:
        if deferred_clauses:
            return {
                "checker_scope": CHECKER_SCOPE,
                "ok": True,
                "verdict": "ALL_DEFERRED",
                "temporal_available_ok": True,
                "citation_binding_ok": True,
                "value_consistency_ok": True,
                "asserted_claims": 0,
                "consistent_claims": 0,
                "inconsistent_claims": 0,
                "unverifiable_reasons": [],
                "mismatch_reasons": [],
                "mismatches": [],
            }
        add_unv("empty_answer_and_claims")
        return {
            "checker_scope": CHECKER_SCOPE,
            "ok": False,
            "verdict": "UNVERIFIABLE",
            "temporal_available_ok": True,
            "citation_binding_ok": False,
            "value_consistency_ok": False,
            "asserted_claims": 0,
            "consistent_claims": 0,
            "inconsistent_claims": 0,
            "unverifiable_reasons": unv_reasons,
            "mismatch_reasons": [],
            "mismatches": [],
        }

    # Check empty sidecar or missing citations when factual answer exists
    if not sidecar_map and (factual_clauses or cit_map):
        citation_ok = False
        value_ok = False
        add_mis("empty_sidecar_nonempty_answer")
    if not cit_map and (factual_clauses or sidecar_map):
        citation_ok = False
        add_mis("missing_actual_citations")

    # Verify exact claim_id set parity across citations, sidecar, and factual clauses
    if set(cit_map.keys()) != set(sidecar_map.keys()):
        citation_ok = False
        add_mis("citation_sidecar_claim_set_mismatch")
    if set(factual_clauses.keys()) != set(sidecar_map.keys()):
        value_ok = False
        add_mis("answer_sidecar_claim_set_mismatch")

    consistent = 0
    inconsistent = 0
    all_keys = sorted(set(cit_map.keys()) | set(sidecar_map.keys()) | set(factual_clauses.keys()))
    for idx, cid_label in enumerate(all_keys, start=1):
        c_errors: List[str] = []
        c_unv: List[str] = []

        if cid_label not in _KNOWN_CLAIM_IDS:
            c_errors.append("unknown_claim_id")

        cit = cit_map.get(cid_label)
        sc = sidecar_map.get(cid_label)
        ans_cl = factual_clauses.get(cid_label)

        if cit is None:
            citation_ok = False
            c_errors.append("missing_citation_entry")
        if sc is None:
            citation_ok = False
            c_errors.append("missing_sidecar_entry")
        if ans_cl is None:
            value_ok = False
            c_errors.append("missing_answer_clause")

        parsed_by_tool: Dict[str, Dict[str, Any]] = {}
        if cit is not None:
            if cit.get("role") != "supporting":
                citation_ok = False
                c_errors.append("non_supporting_citation_role")
            cit_calls = list(cit.get("call_ids") or [])
            if not cit_calls:
                citation_ok = False
                c_errors.append("empty_citation_call_ids")
            if sc is not None:
                sc_calls = list(sc.get("call_ids") or [])
                if sorted(cit_calls) != sorted(sc_calls):
                    citation_ok = False
                    c_errors.append("citation_sidecar_call_ids_mismatch")
            # Always resolve evidence using ACTUAL turn.citations call_ids!
            for call_id in cit_calls:
                if call_id in dup_call_ids:
                    temporal_ok = False
                    c_unv.append("ambiguous_duplicate_call_id")
                    continue
                tc = calls_by_id.get(call_id)
                if tc is None:
                    temporal_ok = False
                    c_errors.append("missing_tool_call")
                    continue
                if tc.get("status") != "success":
                    temporal_ok = False
                    c_errors.append("non_success_tool_call")
                    continue
                del_raw = tc.get("delivered_at")
                if not del_raw:
                    temporal_ok = False
                    c_unv.append("missing_delivered_at")
                    continue
                try:
                    if _parse_ts(str(del_raw)) > ans_ts:
                        temporal_ok = False
                        c_errors.append("delivered_after_answer")
                except Exception:
                    temporal_ok = False
                    c_unv.append("invalid_delivered_at")
                    continue
                tkind, tfields = _parse_tool_evidence_independent(tc)
                if tkind in parsed_by_tool:
                    citation_ok = False
                    c_errors.append("duplicate_tool_kind_in_claim")
                else:
                    parsed_by_tool[tkind] = tfields

        # Verify stock fields against BOTH sidecar AND answer clause
        if cid_label in ("in_stock", "item_offer") and sc is not None and ans_cl is not None:
            st = parsed_by_tool.get("stock")
            if st is None:
                citation_ok = False
                c_errors.append("missing_stock_evidence_binding")
            elif not st.get("valid"):
                c_unv.append("stock_evidence_unknown_or_invalid")
            else:
                if sc.get("item_id") != st["item_id"] or ans_cl.get("item_id") != st["item_id"]:
                    value_ok = False
                    c_errors.append("stock_item_id_mismatch")
                if sc.get("stock_status") != st["stock_status"] or ans_cl.get("stock_status") != st["stock_status"]:
                    value_ok = False
                    c_errors.append("stock_status_mismatch")
                sc_units = sc.get("stock_units")
                ans_units = ans_cl.get("stock_units")
                if not isinstance(sc_units, int) or isinstance(sc_units, bool) or sc_units != st["stock_units"]:
                    value_ok = False
                    c_errors.append("sidecar_stock_units_mismatch")
                if not isinstance(ans_units, int) or isinstance(ans_units, bool) or ans_units != st["stock_units"]:
                    value_ok = False
                    c_errors.append("answer_stock_units_mismatch")

        # Verify price fields (currency + exact Decimal fixed-point) against BOTH sidecar AND answer clause
        if cid_label in ("sale_price", "item_offer") and sc is not None and ans_cl is not None:
            pr = parsed_by_tool.get("price")
            if pr is None:
                citation_ok = False
                c_errors.append("missing_price_evidence_binding")
            elif not pr.get("valid"):
                c_unv.append("price_evidence_invalid")
            else:
                if sc.get("item_id") != pr["item_id"] or ans_cl.get("item_id") != pr["item_id"]:
                    value_ok = False
                    c_errors.append("price_item_id_mismatch")
                if sc.get("currency") != pr["currency"] or ans_cl.get("currency") != pr["currency"]:
                    value_ok = False
                    c_errors.append("currency_mismatch")
                sc_dec = _parse_dec(sc.get("price_amount"))
                ans_dec = ans_cl.get("price_dec")
                if sc_dec is None or sc_dec != pr["price_dec"]:
                    value_ok = False
                    c_errors.append("sidecar_price_amount_mismatch")
                if ans_dec is None or ans_dec != pr["price_dec"]:
                    value_ok = False
                    c_errors.append("answer_price_amount_mismatch")

        # Cross-item check on atomic bundle
        if cid_label == "item_offer":
            st = parsed_by_tool.get("stock")
            pr = parsed_by_tool.get("price")
            if st is not None and pr is not None and st.get("item_id") is not None and pr.get("item_id") is not None:
                if st["item_id"] != pr["item_id"]:
                    value_ok = False
                    c_errors.append("bundle_cross_item_mismatch")

        for u in c_unv:
            add_unv(u)
        for e in c_errors:
            add_mis(e)

        if c_errors or c_unv:
            inconsistent += 1
            mismatches.append(
                {
                    "turn_pos": turn_pos,
                    "claim_pos": idx,
                    "reason_codes": sorted(set(c_errors + c_unv)),
                }
            )
        else:
            consistent += 1

    ok = temporal_ok and citation_ok and value_ok and inconsistent == 0 and not unv_reasons and not mis_reasons
    if ok:
        verdict = "VERIFIED"
    elif mis_reasons:
        verdict = "MISMATCH"
    else:
        verdict = "UNVERIFIABLE"

    return {
        "checker_scope": CHECKER_SCOPE,
        "ok": ok,
        "verdict": verdict,
        "temporal_available_ok": temporal_ok,
        "citation_binding_ok": citation_ok,
        "value_consistency_ok": value_ok,
        "asserted_claims": len(sidecar_claims),
        "consistent_claims": consistent,
        "inconsistent_claims": inconsistent,
        "unverifiable_reasons": sorted(unv_reasons),
        "mismatch_reasons": sorted(mis_reasons),
        "mismatches": mismatches,
    }
