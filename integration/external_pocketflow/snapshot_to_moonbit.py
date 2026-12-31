"""Adapter converting an actual PocketFlow decision snapshot + JSONL trajectory
into the pure MoonBit `verify_field_bindings_json` input format.

ZERO hardcoded mock values: evidence fields are extracted independently from
the actual `tool_calls` content inside `jsonl_line`, citations are copied
verbatim from `turns[assistant_idx]["citations"]`, and assertions are mapped
from the actual `asserted_claims` emitted by PocketFlow.
"""

from __future__ import annotations

import json
import sys
from typing import Any, Dict, List, Optional

from field_consistency import _parse_answer_clauses, _parse_tool_evidence_independent


def build_field_binding_payload(
    jsonl_line: str,
    asserted_claims: List[Dict[str, Any]],
    required_claim_ids: Optional[List[str]] = None,
    required_claims_total: Optional[int] = None,
    has_unparsed_override: Optional[bool] = None,
) -> Dict[str, Any]:
    doc = json.loads(jsonl_line.strip())
    turns = doc.get("turns", [])
    ans_turn = next((t for t in turns if t.get("role") == "assistant"), None)
    if ans_turn is None:
        raise ValueError("missing_assistant_turn")

    _, _, unparsed_cnt, clause_errors = _parse_answer_clauses(str(ans_turn.get("content", "")))
    has_unparsed = bool(unparsed_cnt > 0 or clause_errors) if has_unparsed_override is None else bool(has_unparsed_override)

    evidence: List[Dict[str, Any]] = []
    for t in turns:
        for tc in t.get("tool_calls", []):
            kind, parsed = _parse_tool_evidence_independent(tc)
            fields: List[Dict[str, Any]] = []
            if parsed.get("item_id") is not None:
                fields.append({"key": "item_id", "type": "int", "value": int(parsed["item_id"])})
            else:
                fields.append({"key": "item_id", "type": "unknown"})

            if kind == "stock":
                status = parsed.get("stock_status")
                units = parsed.get("stock_units")
                if status in ("in_stock", "out_of_stock") and parsed.get("valid"):
                    fields.append({"key": "stock_status", "type": "enum", "value": status})
                else:
                    fields.append({"key": "stock_status", "type": "unknown"})
                if isinstance(units, int) and not isinstance(units, bool) and parsed.get("valid"):
                    fields.append({"key": "stock_units", "type": "int", "value": units})
                else:
                    fields.append({"key": "stock_units", "type": "unknown"})
            elif kind == "price":
                cur = parsed.get("currency")
                dec = parsed.get("price_dec")
                if isinstance(cur, str) and parsed.get("valid"):
                    fields.append({"key": "currency", "type": "enum", "value": cur})
                else:
                    fields.append({"key": "currency", "type": "unknown"})
                if dec is not None and parsed.get("valid"):
                    fields.append({"key": "price_amount", "type": "decimal", "value": str(dec)})
                else:
                    fields.append({"key": "price_amount", "type": "unknown"})

            ev_row: Dict[str, Any] = {
                "call_id": str(tc.get("call_id", "")),
                "status": str(tc.get("status", "")),
                "fields": fields,
            }
            if tc.get("delivered_at") is not None:
                ev_row["delivered_at"] = str(tc["delivered_at"])
            evidence.append(ev_row)

    assertions: List[Dict[str, Any]] = []
    for cl in (asserted_claims or []):
        cid = str(cl.get("claim_id", ""))
        exp: List[Dict[str, Any]] = []
        if "item_id" in cl and cl["item_id"] is not None:
            exp.append({"key": "item_id", "type": "int", "value": int(cl["item_id"])})
        if "stock_status" in cl:
            st = cl["stock_status"]
            if st in ("in_stock", "out_of_stock"):
                exp.append({"key": "stock_status", "type": "enum", "value": str(st)})
            else:
                exp.append({"key": "stock_status", "type": "unknown"})
        if "stock_units" in cl:
            su = cl["stock_units"]
            if isinstance(su, int) and not isinstance(su, bool):
                exp.append({"key": "stock_units", "type": "int", "value": su})
            else:
                exp.append({"key": "stock_units", "type": "unknown"})
        if "currency" in cl:
            cur = cl["currency"]
            if isinstance(cur, str):
                exp.append({"key": "currency", "type": "enum", "value": cur})
            else:
                exp.append({"key": "currency", "type": "unknown"})
        if "price_amount" in cl:
            pa = cl["price_amount"]
            if pa is not None:
                exp.append({"key": "price_amount", "type": "decimal", "value": str(pa)})
            else:
                exp.append({"key": "price_amount", "type": "unknown"})
        assertions.append({
            "claim_id": cid,
            "call_ids": [str(x) for x in (cl.get("call_ids") or [])],
            "expected_fields": exp,
        })

    citations = [
        {
            "claim_id": str(c.get("claim_id", "")),
            "role": str(c.get("role", "")),
            "call_ids": [str(x) for x in (c.get("call_ids") or [])],
        }
        for c in (ans_turn.get("citations") or [])
    ]

    payload: Dict[str, Any] = {
        "answer_at": str(ans_turn.get("timestamp", "")),
        "has_unparsed_factual_text": has_unparsed,
        "citations": citations,
        "assertions": assertions,
        "evidence": evidence,
    }
    if required_claim_ids is not None:
        payload["required_claim_ids"] = list(required_claim_ids)
    elif required_claims_total is not None:
        payload["required_claims_total"] = int(required_claims_total)
    else:
        payload["required_claims_total"] = len(assertions)
    return payload


def _main() -> None:
    req = json.loads(sys.stdin.read())
    payload = build_field_binding_payload(
        jsonl_line=req["jsonl"],
        asserted_claims=req["asserted_claims"],
        required_claim_ids=req.get("required_claim_ids"),
        required_claims_total=req.get("required_claims_total"),
        has_unparsed_override=req.get("has_unparsed_factual_text"),
    )
    sys.stdout.write(json.dumps(payload))


if __name__ == "__main__":
    _main()
