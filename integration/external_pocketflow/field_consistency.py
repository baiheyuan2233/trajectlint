"""Deterministic, demo-scoped structured field-consistency checker.

Scope notice:
  This checker verifies structured fields (`item_id`, `stock_status`,
  `stock_units`, `currency`, `price_amount`) between asserted claims, cited
  delivered tool payloads, and assistant answer text for the PocketFlow demo.
  It is NOT a general natural-language fact-checking engine.
"""

from __future__ import annotations

from datetime import datetime
import json
from typing import Any, Dict, List

from agent_instrumented import parse_structured_tool_content

CHECKER_SCOPE = "demo_deterministic_structured_field_checker_not_general_fact_checking"


def _parse_ts(ts: str) -> datetime:
    return datetime.fromisoformat(ts.replace("Z", "+00:00"))


def check_claim_field_consistency(
    jsonl_line: str,
    asserted_claims: List[Dict[str, Any]],
) -> Dict[str, Any]:
    doc = json.loads(jsonl_line.strip())
    ans_turn = next(t for t in doc["turns"] if t["role"] == "assistant")
    ans_text = ans_turn["content"]
    ans_ts = _parse_ts(ans_turn["timestamp"])
    calls_by_id = {tc["call_id"]: tc for tc in ans_turn.get("tool_calls", [])}

    consistent = 0
    inconsistent = 0
    mismatches: List[Dict[str, Any]] = []

    for claim in asserted_claims:
        cid_label = claim["claim_id"]
        claim_errors: List[str] = []
        call_ids = claim.get("call_ids", [])
        if not call_ids:
            claim_errors.append("missing_call_ids")

        parsed_by_tool: Dict[str, Dict[str, Any]] = {}
        for call_id in call_ids:
            tc = calls_by_id.get(call_id)
            if tc is None:
                claim_errors.append(f"missing_tool_call:{call_id}")
                continue
            if tc.get("status") != "success":
                claim_errors.append(f"non_success_tool_call:{call_id}")
                continue
            del_at = tc.get("delivered_at")
            if not del_at:
                claim_errors.append(f"missing_delivered_at:{call_id}")
                continue
            if _parse_ts(del_at) > ans_ts:
                claim_errors.append(f"delivered_after_answer:{call_id}")
            tname = tc.get("tool_name", "")
            tool_key = "stock" if tname.startswith("stock") else "price" if tname.startswith("price") else tname
            parsed_by_tool[tool_key] = parse_structured_tool_content(
                tool_key, tc.get("content", "")
            )

        if cid_label in ("in_stock", "item_offer"):
            st = parsed_by_tool.get("stock")
            if st is None:
                claim_errors.append("missing_stock_evidence")
            else:
                if claim.get("item_id") != st.get("item_id"):
                    claim_errors.append("item_id_mismatch_stock")
                if claim.get("stock_status") != st.get("stock_status"):
                    claim_errors.append("stock_status_mismatch")
                if claim.get("stock_units") != st.get("stock_units"):
                    claim_errors.append("stock_units_mismatch")
                expected_phrase = (
                    "in stock" if st["stock_status"] == "in_stock" else "out of stock"
                )
                if expected_phrase not in ans_text.lower():
                    claim_errors.append("answer_text_stock_status_mismatch")
                if f"item {st['item_id']}" not in ans_text.lower():
                    claim_errors.append("answer_text_item_id_mismatch")

        if cid_label in ("sale_price", "item_offer"):
            pr = parsed_by_tool.get("price")
            if pr is None:
                claim_errors.append("missing_price_evidence")
            else:
                if claim.get("item_id") != pr.get("item_id"):
                    claim_errors.append("item_id_mismatch_price")
                if claim.get("currency") != pr.get("currency"):
                    claim_errors.append("currency_mismatch")
                if claim.get("price_amount") != pr.get("price_amount"):
                    claim_errors.append("price_amount_mismatch")
                expected_price = f"{pr['currency']} {pr['price_amount']}"
                if expected_price not in ans_text:
                    claim_errors.append("answer_text_price_mismatch")

        if claim_errors:
            inconsistent += 1
            mismatches.append({"claim_id": cid_label, "errors": claim_errors})
        else:
            consistent += 1

    return {
        "checker_scope": CHECKER_SCOPE,
        "ok": inconsistent == 0,
        "asserted_claims": len(asserted_claims),
        "consistent_claims": consistent,
        "inconsistent_claims": inconsistent,
        "mismatches": mismatches,
    }
