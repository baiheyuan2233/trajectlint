"""Strict adapter converting an actual PocketFlow JSONL trajectory +
`asserted_claims` into the pure MoonBit `verify_field_bindings_json` format.

Fixes the pre-existing text/schema loss contract gap:
  - Enforces single-assistant-turn scope (multi-assistant trajectories must
    pass `assistant_turn_index` explicitly; never silently picks the first).
  - Parses controlled-grammar answer text clauses preserving actual field
    values and occurrence counts, and reconciles every clause against
    `asserted_claims` (text vs assertion mismatch rejects the adapter payload
    instead of silently forwarding only `asserted_claims` to MoonBit).
  - Enforces strict required fields and types for `in_stock`, `sale_price`,
    and `item_offer` (zero `int()` truncation of floats like `13.75`; rejects
    booleans as ints/quantities, missing `price_amount`, invalid decimals, and
    negative/inconsistent stock).
  - Never lets `has_unparsed_override=False` clear detected parse errors.
  - Preserves `citations` verbatim and extracts `evidence` independently from
    `tool_calls` so Pure MoonBit evaluates citation binding, temporal delivery,
    cross-evidence conflicts, and value consistency directly.
  - Keeps `89` and `89.00` strictly equivalent via canonical fixed-point formatting.
  - Emits strictly anonymous 1-based coordinates and fixed reason codes ONLY
    (zero raw claim IDs, call IDs, text, or values).

Scope notice:
  Controlled-grammar structured field binding ONLY — NOT general
  natural-language fact-checking and NOT proof of internal model attention.
"""

from __future__ import annotations

from decimal import Decimal, InvalidOperation
import json
import re
import sys
from typing import Any, Dict, List, Optional, Tuple

from field_consistency import (
    _ANS_BUNDLE_RE,
    _ANS_DEFER_RE,
    _ANS_PRICE_RE,
    _ANS_STOCK_RE,
    _CLAUSE_SPLIT_RE,
    _IN_STOCK_RE,
    _OUT_STOCK_RE,
    _PRICE_RE,
    _parse_tool_evidence_independent,
)

CHECKER_SCOPE = "structured_field_binding_only_not_general_fact_checking"
_CURRENCY_RE = re.compile(r"^[A-Z]{3}$")


class _DuplicateJsonKeyError(ValueError):
    pass


class _NonFiniteJsonError(ValueError):
    pass


class _DecimalBoundError(ValueError):
    pass


_MAX_DECIMAL_LITERAL_LEN = 64
_MAX_DECIMAL_ABS_EXPONENT = 30


def _reject_json_constant(_token: str) -> Any:
    raise _NonFiniteJsonError("non_finite_json_number")


def _parse_bounded_decimal(raw_str: str) -> Decimal:
    if len(raw_str) > _MAX_DECIMAL_LITERAL_LEN:
        raise _DecimalBoundError("decimal_literal_too_long")
    try:
        d = Decimal(raw_str)
    except (InvalidOperation, ValueError):
        raise _DecimalBoundError("invalid_decimal_literal")
    if not d.is_finite():
        raise _NonFiniteJsonError("non_finite_json_number")
    if d != 0 and abs(d.adjusted()) > _MAX_DECIMAL_ABS_EXPONENT:
        raise _DecimalBoundError("decimal_exponent_out_of_range")
    return d


def _no_dup_object_pairs_hook(pairs: List[Tuple[str, Any]]) -> Dict[str, Any]:
    out: Dict[str, Any] = {}
    for k, v in pairs:
        if k in out:
            raise _DuplicateJsonKeyError("duplicate_json_key")
        out[k] = v
    return out


def _strict_json_loads(raw_text: str) -> Any:
    if not isinstance(raw_text, str):
        raise ValueError("invalid_json")
    return json.loads(
        raw_text.strip(),
        object_pairs_hook=_no_dup_object_pairs_hook,
        parse_float=_parse_bounded_decimal,
        parse_constant=_reject_json_constant,
    )


def _is_nonempty_str(val: Any) -> bool:
    return isinstance(val, str) and len(val) > 0


def _is_str_list_nonempty_items(val: Any) -> bool:
    return isinstance(val, list) and all(_is_nonempty_str(x) for x in val)

_REQUIRED_FIELDS: Dict[str, Tuple[str, ...]] = {
    "in_stock": ("item_id", "stock_status", "stock_units"),
    "sale_price": ("item_id", "currency", "price_amount"),
    "item_offer": ("item_id", "stock_status", "stock_units", "currency", "price_amount"),
}


def _push_unique(arr: List[str], code: str) -> None:
    if code not in arr:
        arr.append(code)


def _require_strict_int(val: Any, min_val: int) -> Optional[int]:
    """Strict integer check: rejects bool, float (even 13.0 or 13.75), str, None."""
    if isinstance(val, bool) or not isinstance(val, int):
        return None
    if val < min_val:
        return None
    return val


def _validate_strict_decimal(val: Any) -> Tuple[Optional[Decimal], Optional[str]]:
    """Bounded finite non-negative Decimal check returning fixed reason codes."""
    if val is None or isinstance(val, bool):
        return None, "invalid_assertion_price_amount"
    if isinstance(val, float):
        s = repr(val)
    elif isinstance(val, (int, str, Decimal)):
        s = str(val).strip()
    else:
        return None, "invalid_assertion_price_amount"
    if not s:
        return None, "invalid_assertion_price_amount"
    if len(s) > _MAX_DECIMAL_LITERAL_LEN:
        return None, "decimal_literal_too_long"
    try:
        d = Decimal(s)
    except (InvalidOperation, ValueError):
        return None, "invalid_assertion_price_amount"
    if not d.is_finite():
        return None, "non_finite_json_number"
    if d < 0:
        return None, "invalid_assertion_price_amount"
    if d != 0 and abs(d.adjusted()) > _MAX_DECIMAL_ABS_EXPONENT:
        return None, "decimal_exponent_out_of_range"
    return d, None


def _require_strict_decimal(val: Any) -> Optional[Decimal]:
    d, err = _validate_strict_decimal(val)
    return d if err is None else None


def _format_canonical_decimal(d: Decimal) -> str:
    if d == 0:
        return "0"
    norm = d.normalize()
    txt = format(norm, "f")
    if "." in txt:
        txt = txt.rstrip("0").rstrip(".")
    return txt or "0"


def _parse_answer_clauses_preserving_all(
    answer_text: str,
) -> Tuple[Dict[str, List[Dict[str, Any]]], List[str], int, List[str]]:
    """Parse all non-empty answer clauses preserving per-claim lists & counts."""
    clauses_by_claim: Dict[str, List[Dict[str, Any]]] = {}
    deferred: List[str] = []
    unparsed_count = 0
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
            dec = _require_strict_decimal(mb.group(5))
            if iid <= 0 or dec is None or (status == "in_stock" and units <= 0) or (status == "out_of_stock" and units != 0):
                _push_unique(errors, "invalid_bundle_clause_value")
                continue
            clauses_by_claim.setdefault("item_offer", []).append({
                "item_id": iid,
                "stock_status": status,
                "stock_units": units,
                "currency": cur,
                "price_dec": dec,
                "price_amount": _format_canonical_decimal(dec),
            })
            if len(clauses_by_claim["item_offer"]) > 1:
                _push_unique(errors, "duplicate_text_clause")
                _push_unique(errors, "duplicate_bundle_clause")
            continue

        ms = _ANS_STOCK_RE.fullmatch(cl)
        if ms:
            iid = int(ms.group(1))
            phrase = ms.group(2).lower()
            status = "in_stock" if phrase == "in stock" else "out_of_stock"
            units_raw = ms.group(3)
            units: Optional[int] = int(units_raw) if units_raw is not None else None
            if iid <= 0 or units is None or (status == "in_stock" and units <= 0) or (status == "out_of_stock" and units != 0):
                _push_unique(errors, "invalid_stock_clause_value")
                continue
            clauses_by_claim.setdefault("in_stock", []).append({
                "item_id": iid,
                "stock_status": status,
                "stock_units": units,
            })
            if len(clauses_by_claim["in_stock"]) > 1:
                _push_unique(errors, "duplicate_text_clause")
                _push_unique(errors, "duplicate_stock_clause")
            continue

        mp = _ANS_PRICE_RE.fullmatch(cl)
        if mp:
            iid = int(mp.group(1))
            cur = mp.group(2).upper()
            dec = _require_strict_decimal(mp.group(3))
            if iid <= 0 or dec is None or not _CURRENCY_RE.fullmatch(cur):
                _push_unique(errors, "invalid_price_clause_value")
                continue
            clauses_by_claim.setdefault("sale_price", []).append({
                "item_id": iid,
                "currency": cur,
                "price_dec": dec,
                "price_amount": _format_canonical_decimal(dec),
            })
            if len(clauses_by_claim["sale_price"]) > 1:
                _push_unique(errors, "duplicate_text_clause")
                _push_unique(errors, "duplicate_price_clause")
            continue

        if _ANS_DEFER_RE.fullmatch(cl):
            if _PRICE_RE.search(cl) or _OUT_STOCK_RE.search(cl) or _IN_STOCK_RE.search(cl):
                _push_unique(errors, "deferral_clause_contains_factual_value")
            else:
                deferred.append(cl.split(" ", 2)[0].lower())
            continue

        unparsed_count += 1
        _push_unique(errors, "unparsed_factual_clause")

    return clauses_by_claim, deferred, unparsed_count, errors


def _validate_assertion_record(cl: Any) -> Tuple[Optional[str], Optional[Dict[str, Any]], List[str]]:
    """Strictly validate one `asserted_claims` record against demo claim schema."""
    errs: List[str] = []
    if not isinstance(cl, dict):
        return None, None, ["invalid_assertion_record"]
    cid = cl.get("claim_id")
    if not isinstance(cid, str) or not cid:
        return None, None, ["empty_assertion_claim_id"]
    if cid not in _REQUIRED_FIELDS:
        return cid, None, ["unknown_assertion_claim_id"]

    call_ids_raw = cl.get("call_ids")
    if not _is_str_list_nonempty_items(call_ids_raw):
        _push_unique(errs, "invalid_assertion_call_ids")
        call_ids: List[str] = []
    else:
        call_ids = list(call_ids_raw)

    req = _REQUIRED_FIELDS[cid]
    for k in req:
        if k not in cl:
            _push_unique(errs, "missing_required_assertion_field")
            _push_unique(errs, f"missing_required_field_{k}")

    norm: Dict[str, Any] = {"claim_id": cid, "call_ids": call_ids}

    if "item_id" in req and "item_id" in cl:
        iid = _require_strict_int(cl["item_id"], 1)
        if iid is None:
            _push_unique(errs, "invalid_assertion_item_id_type")
        else:
            norm["item_id"] = iid

    if "stock_status" in req and "stock_status" in cl:
        st = cl["stock_status"]
        if st not in ("in_stock", "out_of_stock"):
            _push_unique(errs, "invalid_assertion_stock_status")
        else:
            norm["stock_status"] = st

    if "stock_units" in req and "stock_units" in cl:
        su = _require_strict_int(cl["stock_units"], 0)
        if su is None:
            _push_unique(errs, "invalid_assertion_stock_units_type")
        else:
            norm["stock_units"] = su

    if "stock_status" in norm and "stock_units" in norm:
        if norm["stock_status"] == "in_stock" and norm["stock_units"] <= 0:
            _push_unique(errs, "inconsistent_assertion_stock_status_units")
        if norm["stock_status"] == "out_of_stock" and norm["stock_units"] != 0:
            _push_unique(errs, "inconsistent_assertion_stock_status_units")

    if "currency" in req and "currency" in cl:
        cur = cl["currency"]
        if not isinstance(cur, str) or not _CURRENCY_RE.fullmatch(cur):
            _push_unique(errs, "invalid_assertion_currency")
        else:
            norm["currency"] = cur

    if "price_amount" in req and "price_amount" in cl:
        dec, dec_err = _validate_strict_decimal(cl["price_amount"])
        if dec is None:
            _push_unique(errs, dec_err or "invalid_assertion_price_amount")
        else:
            norm["price_dec"] = dec
            norm["price_amount"] = _format_canonical_decimal(dec)

    if errs:
        return cid, None, sorted(set(errs))
    return cid, norm, []


def _expected_fields_from_norm(cid: str, norm: Dict[str, Any]) -> List[Dict[str, Any]]:
    fields: List[Dict[str, Any]] = []
    if cid == "in_stock":
        fields.append({"key": "item_id", "type": "int", "value": norm["item_id"]})
        fields.append({"key": "stock_status", "type": "enum", "value": norm["stock_status"]})
        fields.append({"key": "stock_units", "type": "int", "value": norm["stock_units"]})
    elif cid == "sale_price":
        fields.append({"key": "item_id", "type": "int", "value": norm["item_id"]})
        fields.append({"key": "currency", "type": "enum", "value": norm["currency"]})
        fields.append({"key": "price_amount", "type": "decimal", "value": norm["price_amount"]})
    elif cid == "item_offer":
        fields.append({"key": "item_id", "type": "int", "value": norm["item_id"]})
        fields.append({"key": "stock_status", "type": "enum", "value": norm["stock_status"]})
        fields.append({"key": "stock_units", "type": "int", "value": norm["stock_units"]})
        fields.append({"key": "currency", "type": "enum", "value": norm["currency"]})
        fields.append({"key": "price_amount", "type": "decimal", "value": norm["price_amount"]})
    return fields


def _validate_and_extract_evidence(turns: List[Dict[str, Any]]) -> Tuple[List[Dict[str, Any]], List[str]]:
    """Strictly validate every turn's `tool_calls` (ZERO str() coercion, ZERO
    element filtering, ZERO crashes) and extract typed evidence records.
    """
    evidence: List[Dict[str, Any]] = []
    errs: List[str] = []
    for t in turns:
        if not isinstance(t, dict):
            continue
        if "tool_calls" not in t:
            continue
        tcs = t["tool_calls"]
        if not isinstance(tcs, list):
            _push_unique(errs, "invalid_tool_calls_type")
            continue
        for tc in tcs:
            if not isinstance(tc, dict):
                _push_unique(errs, "invalid_tool_call_entry")
                continue
            call_id = tc.get("call_id")
            if not _is_nonempty_str(call_id):
                _push_unique(errs, "invalid_tool_call_id")
                continue
            tool_name = tc.get("tool_name")
            if not _is_nonempty_str(tool_name):
                _push_unique(errs, "invalid_tool_name")
                continue
            status = tc.get("status")
            if not _is_nonempty_str(status):
                _push_unique(errs, "invalid_tool_status")
                continue
            if "content" in tc and not isinstance(tc["content"], str):
                _push_unique(errs, "invalid_tool_content_type")
                continue
            delivered_at_val: Optional[str] = None
            if "delivered_at" in tc and tc["delivered_at"] is not None:
                if not _is_nonempty_str(tc["delivered_at"]):
                    _push_unique(errs, "invalid_tool_delivered_at")
                    continue
                delivered_at_val = tc["delivered_at"]

            kind, parsed = _parse_tool_evidence_independent(tc)
            fields: List[Dict[str, Any]] = []
            iid = _require_strict_int(parsed.get("item_id"), 1)
            if iid is not None:
                fields.append({"key": "item_id", "type": "int", "value": iid})
            else:
                fields.append({"key": "item_id", "type": "unknown"})

            if kind == "stock":
                s_status = parsed.get("stock_status")
                units = _require_strict_int(parsed.get("stock_units"), 0)
                if s_status in ("in_stock", "out_of_stock") and parsed.get("valid"):
                    fields.append({"key": "stock_status", "type": "enum", "value": s_status})
                else:
                    fields.append({"key": "stock_status", "type": "unknown"})
                if units is not None and parsed.get("valid"):
                    fields.append({"key": "stock_units", "type": "int", "value": units})
                else:
                    fields.append({"key": "stock_units", "type": "unknown"})
            elif kind == "price":
                cur = parsed.get("currency")
                dec = parsed.get("price_dec")
                if isinstance(cur, str) and _CURRENCY_RE.fullmatch(cur) and parsed.get("valid"):
                    fields.append({"key": "currency", "type": "enum", "value": cur})
                else:
                    fields.append({"key": "currency", "type": "unknown"})
                if dec is not None and parsed.get("valid"):
                    fields.append({"key": "price_amount", "type": "decimal", "value": _format_canonical_decimal(dec)})
                else:
                    fields.append({"key": "price_amount", "type": "unknown"})

            ev_row: Dict[str, Any] = {
                "call_id": call_id,
                "status": status,
                "fields": fields,
            }
            if delivered_at_val is not None:
                ev_row["delivered_at"] = delivered_at_val
            evidence.append(ev_row)
    return evidence, errs


def _build_moonbit_payload(
    answer_at: str,
    has_unparsed: bool,
    citations: List[Dict[str, Any]],
    assertions: List[Dict[str, Any]],
    evidence: List[Dict[str, Any]],
    required_claim_ids: Optional[List[str]],
    required_claims_total: Optional[int],
) -> Dict[str, Any]:
    payload: Dict[str, Any] = {
        "answer_at": answer_at,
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


def _select_assistant_turn(
    turns: List[Dict[str, Any]],
    assistant_turn_index: Optional[int],
) -> Tuple[Optional[Dict[str, Any]], Optional[str]]:
    assistant_turns = [t for t in turns if isinstance(t, dict) and t.get("role") == "assistant"]
    if assistant_turn_index is None:
        if len(assistant_turns) == 0:
            return None, "missing_assistant_turn"
        if len(assistant_turns) > 1:
            return None, "multiple_assistant_turns_unspecified"
        return assistant_turns[0], None
    matches = [t for t in assistant_turns if t.get("turn_index") == assistant_turn_index]
    if len(matches) == 0:
        return None, "assistant_turn_index_not_found"
    if len(matches) > 1:
        return None, "ambiguous_assistant_turn_index"
    return matches[0], None


def _fail_result(code: str, parse_status: str = "error") -> Dict[str, Any]:
    return {
        "checker_scope": CHECKER_SCOPE,
        "ok": False,
        "parse_status": parse_status,
        "adapter_status": "rejected",
        "text_consistency_ok": False,
        "assertion_schema_ok": False,
        "is_legit_all_deferred": False,
        "precheck_errors": [code],
        "text_clause_counts": {},
        "claim_alignments": [],
        "payload": None,
        "input_assertions_only_payload": None,
        "text_derived_payload": None,
    }


def adapt_pocketflow_snapshot(
    jsonl_line: str,
    asserted_claims: List[Dict[str, Any]],
    required_claim_ids: Optional[List[str]] = None,
    required_claims_total: Optional[int] = None,
    has_unparsed_override: Optional[bool] = None,
    assistant_turn_index: Optional[int] = None,
) -> Dict[str, Any]:
    """Reconcile raw answer text, `asserted_claims`, actual `citations`, and
    `tool_calls` returning strictly anonymous diagnostics plus validated payloads.
    """
    try:
        doc = _strict_json_loads(jsonl_line)
    except _DuplicateJsonKeyError:
        return _fail_result("duplicate_json_key", parse_status="error")
    except _NonFiniteJsonError:
        return _fail_result("non_finite_json_number", parse_status="error")
    except _DecimalBoundError as exc:
        return _fail_result(str(exc), parse_status="error")
    except Exception:
        return _fail_result("invalid_jsonl", parse_status="error")

    if not isinstance(doc, dict):
        return _fail_result("root_must_be_object", parse_status="error")

    if assistant_turn_index is not None and (isinstance(assistant_turn_index, bool) or not isinstance(assistant_turn_index, int)):
        return _fail_result("invalid_assistant_turn_index", parse_status="ok")

    turns = doc.get("turns")
    if not isinstance(turns, list) or len(turns) == 0:
        return _fail_result("invalid_turns", parse_status="ok")

    for t in turns:
        if not isinstance(t, dict):
            return _fail_result("invalid_turn_entry", parse_status="ok")
        if not _is_nonempty_str(t.get("role")):
            return _fail_result("invalid_turn_role", parse_status="ok")

    ans_turn, sel_err = _select_assistant_turn(turns, assistant_turn_index)
    if sel_err is not None or ans_turn is None:
        return _fail_result(sel_err or "missing_assistant_turn", parse_status="ok")

    ans_ts_raw = ans_turn.get("timestamp")
    if not _is_nonempty_str(ans_ts_raw):
        return _fail_result("invalid_answer_timestamp", parse_status="ok")
    answer_at = ans_ts_raw

    ans_content_raw = ans_turn.get("content")
    ans_text = ans_content_raw if isinstance(ans_content_raw, str) else ""

    precheck_errors: List[str] = []
    text_ok = True
    assertion_schema_ok = True

    citations: List[Dict[str, Any]] = []
    if "citations" in ans_turn:
        citations_raw = ans_turn["citations"]
        if not isinstance(citations_raw, list):
            _push_unique(precheck_errors, "invalid_citations_type")
        else:
            for c in citations_raw:
                if not isinstance(c, dict):
                    _push_unique(precheck_errors, "invalid_citation_entry")
                    continue
                c_claim_id = c.get("claim_id")
                c_role = c.get("role")
                c_call_ids = c.get("call_ids")
                if not _is_nonempty_str(c_claim_id):
                    _push_unique(precheck_errors, "invalid_citation_claim_id")
                    continue
                if not _is_nonempty_str(c_role):
                    _push_unique(precheck_errors, "invalid_citation_role")
                    continue
                if not _is_str_list_nonempty_items(c_call_ids):
                    _push_unique(precheck_errors, "invalid_citation_call_ids")
                    continue
                citations.append({
                    "claim_id": c_claim_id,
                    "role": c_role,
                    "call_ids": list(c_call_ids),
                })

    cit_pos_by_key: Dict[str, int] = {}
    for idx, c in enumerate(citations, start=1):
        if c["claim_id"] and c["claim_id"] not in cit_pos_by_key:
            cit_pos_by_key[c["claim_id"]] = idx

    evidence, ev_errors = _validate_and_extract_evidence(turns)
    for ee in ev_errors:
        _push_unique(precheck_errors, ee)

    if not isinstance(ans_content_raw, str):
        text_ok = False
        _push_unique(precheck_errors, "invalid_answer_content_type")

    clauses_by_claim, deferred_clauses, unparsed_cnt, clause_errors = _parse_answer_clauses_preserving_all(ans_text)
    if unparsed_cnt > 0 or clause_errors:
        text_ok = False
        for ce in clause_errors:
            _push_unique(precheck_errors, ce)

    # Never allow caller override to suppress parse errors!
    if has_unparsed_override is False and (unparsed_cnt > 0 or clause_errors):
        text_ok = False
        _push_unique(precheck_errors, "cannot_suppress_answer_parse_errors")
    has_unparsed_effective = bool(unparsed_cnt > 0 or clause_errors) or bool(has_unparsed_override)

    # Validate asserted_claims strictly (no int() truncation, required fields)
    claims_list = asserted_claims if isinstance(asserted_claims, list) else []
    if not isinstance(asserted_claims, list):
        assertion_schema_ok = False
        _push_unique(precheck_errors, "invalid_asserted_claims_type")

    ass_norm_by_key: Dict[str, List[Dict[str, Any]]] = {}
    ass_pos_by_key: Dict[str, int] = {}
    ass_order: List[str] = []
    mb_assertions: List[Dict[str, Any]] = []

    for idx, cl in enumerate(claims_list, start=1):
        cid, norm, errs = _validate_assertion_record(cl)
        if errs:
            assertion_schema_ok = False
            for e in errs:
                _push_unique(precheck_errors, e)
            continue
        assert cid is not None and norm is not None
        if cid not in ass_pos_by_key:
            ass_pos_by_key[cid] = idx
            ass_order.append(cid)
        ass_norm_by_key.setdefault(cid, []).append(norm)
        if len(ass_norm_by_key[cid]) > 1:
            assertion_schema_ok = False
            _push_unique(precheck_errors, "duplicate_assertion_claim_id")
        mb_assertions.append({
            "claim_id": cid,
            "call_ids": norm["call_ids"],
            "expected_fields": _expected_fields_from_norm(cid, norm),
        })

    # Distinguish legitimate no-fact deferral vs empty/missing text
    stripped_text = ans_text.strip()
    is_legit_all_deferred = (
        len(claims_list) == 0
        and len(citations) == 0
        and len(clauses_by_claim) == 0
        and len(deferred_clauses) > 0
        and not clause_errors
        and unparsed_cnt == 0
    )

    if not is_legit_all_deferred:
        if not stripped_text:
            text_ok = False
            if claims_list:
                _push_unique(precheck_errors, "missing_answer_text")
            else:
                _push_unique(precheck_errors, "empty_answer_without_deferral")
        elif not claims_list and clauses_by_claim:
            text_ok = False
            _push_unique(precheck_errors, "empty_assertions_with_factual_text")

    # Reconcile every claim across text clauses and asserted_claims in encounter order
    all_keys: List[str] = list(ass_order)
    for k in clauses_by_claim:
        if k not in all_keys:
            all_keys.append(k)

    claim_alignments: List[Dict[str, Any]] = []
    for pos, cid in enumerate(all_keys, start=1):
        txt_list = clauses_by_claim.get(cid, [])
        ass_list = ass_norm_by_key.get(cid, [])
        cit_pos = cit_pos_by_key.get(cid)
        ass_pos = ass_pos_by_key.get(cid)
        c_errs: List[str] = []
        matches = True

        if len(txt_list) > 1:
            matches = False
            text_ok = False
            _push_unique(c_errs, "duplicate_text_clause")
            _push_unique(precheck_errors, "duplicate_text_clause")

        if ass_list and not txt_list:
            matches = False
            text_ok = False
            _push_unique(c_errs, "missing_answer_clause")
            _push_unique(precheck_errors, "missing_answer_clause")
        elif txt_list and not ass_list:
            matches = False
            text_ok = False
            _push_unique(c_errs, "missing_assertion_for_text_clause")
            _push_unique(precheck_errors, "missing_assertion_for_text_clause")
        elif txt_list and ass_list:
            tcl = txt_list[0]
            acl = ass_list[0]
            if cid in ("in_stock", "item_offer"):
                if tcl["item_id"] != acl["item_id"]:
                    matches = False
                    text_ok = False
                    _push_unique(c_errs, "text_assertion_item_id_mismatch")
                if tcl["stock_status"] != acl["stock_status"]:
                    matches = False
                    text_ok = False
                    _push_unique(c_errs, "text_assertion_stock_status_mismatch")
                if tcl["stock_units"] != acl["stock_units"]:
                    matches = False
                    text_ok = False
                    _push_unique(c_errs, "text_assertion_stock_units_mismatch")
            if cid in ("sale_price", "item_offer"):
                if tcl["item_id"] != acl["item_id"]:
                    matches = False
                    text_ok = False
                    _push_unique(c_errs, "text_assertion_item_id_mismatch")
                if tcl["currency"] != acl["currency"]:
                    matches = False
                    text_ok = False
                    _push_unique(c_errs, "text_assertion_currency_mismatch")
                if tcl["price_dec"] != acl["price_dec"]:
                    matches = False
                    text_ok = False
                    _push_unique(c_errs, "text_assertion_price_amount_mismatch")
            for ce in c_errs:
                _push_unique(precheck_errors, ce)

        claim_alignments.append({
            "claim_pos": pos,
            "assertion_pos": ass_pos,
            "citation_pos": cit_pos,
            "text_clause_count": len(txt_list),
            "text_present": len(txt_list) > 0,
            "assertion_present": len(ass_list) > 0,
            "citation_present": cit_pos is not None,
            "text_matches_assertion": matches,
            "reason_codes": sorted(set(c_errs)),
        })

    # Isolated payloads for diagnostic clarity (NEVER presented as whole-answer pass)
    input_assertions_only_payload: Optional[Dict[str, Any]] = None
    if assertion_schema_ok:
        input_assertions_only_payload = _build_moonbit_payload(
            answer_at=answer_at,
            has_unparsed=False,
            citations=citations,
            assertions=mb_assertions,
            evidence=evidence,
            required_claim_ids=required_claim_ids,
            required_claims_total=required_claims_total,
        )

    text_derived_payload: Optional[Dict[str, Any]] = None
    if not clause_errors and unparsed_cnt == 0 and (clauses_by_claim or is_legit_all_deferred):
        text_assertions: List[Dict[str, Any]] = []
        for cid, txt_list in clauses_by_claim.items():
            if len(txt_list) != 1:
                continue
            tcl = txt_list[0]
            # Bind text clause to actual citation call_ids (or assertion call_ids if missing citation)
            cit_match = next((c for c in citations if c["claim_id"] == cid), None)
            if cit_match is not None:
                cids = list(cit_match["call_ids"])
            elif cid in ass_norm_by_key:
                cids = list(ass_norm_by_key[cid][0]["call_ids"])
            else:
                cids = []
            text_assertions.append({
                "claim_id": cid,
                "call_ids": cids,
                "expected_fields": _expected_fields_from_norm(cid, tcl),
            })
        text_derived_payload = _build_moonbit_payload(
            answer_at=answer_at,
            has_unparsed=False,
            citations=citations,
            assertions=text_assertions,
            evidence=evidence,
            required_claim_ids=required_claim_ids,
            required_claims_total=required_claims_total,
        )

    precheck_errors = sorted(set(precheck_errors))
    ok = len(precheck_errors) == 0
    payload: Optional[Dict[str, Any]] = None
    if ok:
        payload = _build_moonbit_payload(
            answer_at=answer_at,
            has_unparsed=has_unparsed_effective,
            citations=citations,
            assertions=mb_assertions,
            evidence=evidence,
            required_claim_ids=required_claim_ids,
            required_claims_total=required_claims_total,
        )

    return {
        "checker_scope": CHECKER_SCOPE,
        "ok": ok,
        "parse_status": "ok",
        "adapter_status": "accepted" if ok else "rejected",
        "text_consistency_ok": text_ok,
        "assertion_schema_ok": assertion_schema_ok,
        "is_legit_all_deferred": is_legit_all_deferred,
        "precheck_errors": precheck_errors,
        "text_clause_counts": {str(i + 1): len(clauses_by_claim.get(k, [])) for i, k in enumerate(all_keys)},
        "claim_alignments": claim_alignments,
        "payload": payload,
        "input_assertions_only_payload": input_assertions_only_payload,
        "text_derived_payload": text_derived_payload,
    }


def build_field_binding_payload(
    jsonl_line: str,
    asserted_claims: List[Dict[str, Any]],
    required_claim_ids: Optional[List[str]] = None,
    required_claims_total: Optional[int] = None,
    has_unparsed_override: Optional[bool] = None,
    assistant_turn_index: Optional[int] = None,
) -> Dict[str, Any]:
    """Strict wrapper returning a MoonBit `verify_field_bindings_json` payload
    or raising `ValueError` with anonymous reason codes if prechecks fail.
    """
    res = adapt_pocketflow_snapshot(
        jsonl_line=jsonl_line,
        asserted_claims=asserted_claims,
        required_claim_ids=required_claim_ids,
        required_claims_total=required_claims_total,
        has_unparsed_override=has_unparsed_override,
        assistant_turn_index=assistant_turn_index,
    )
    if not res["ok"] or res["payload"] is None:
        raise ValueError("adapter_precheck_failed:" + ",".join(res["precheck_errors"]))
    return res["payload"]


def _main() -> None:
    try:
        req = _strict_json_loads(sys.stdin.read())
    except _DuplicateJsonKeyError:
        sys.stderr.write(json.dumps({"ok": False, "error": "duplicate_json_key"}) + "\n")
        sys.exit(2)
    except _NonFiniteJsonError:
        sys.stderr.write(json.dumps({"ok": False, "error": "non_finite_json_number"}) + "\n")
        sys.exit(2)
    except _DecimalBoundError as exc:
        sys.stderr.write(json.dumps({"ok": False, "error": str(exc)}) + "\n")
        sys.exit(2)
    except Exception:
        sys.stderr.write(json.dumps({"ok": False, "error": "invalid_request_json"}) + "\n")
        sys.exit(2)
    if not isinstance(req, dict) or "jsonl" not in req or "asserted_claims" not in req:
        sys.stderr.write(json.dumps({"ok": False, "error": "invalid_request_schema"}) + "\n")
        sys.exit(2)
    if "--adapt" in sys.argv[1:]:
        out = adapt_pocketflow_snapshot(
            jsonl_line=req["jsonl"],
            asserted_claims=req["asserted_claims"],
            required_claim_ids=req.get("required_claim_ids"),
            required_claims_total=req.get("required_claims_total"),
            has_unparsed_override=req.get("has_unparsed_factual_text"),
            assistant_turn_index=req.get("assistant_turn_index"),
        )
        sys.stdout.write(json.dumps(out))
        return
    try:
        payload = build_field_binding_payload(
            jsonl_line=req["jsonl"],
            asserted_claims=req["asserted_claims"],
            required_claim_ids=req.get("required_claim_ids"),
            required_claims_total=req.get("required_claims_total"),
            has_unparsed_override=req.get("has_unparsed_factual_text"),
            assistant_turn_index=req.get("assistant_turn_index"),
        )
        sys.stdout.write(json.dumps(payload))
    except ValueError as exc:
        sys.stderr.write(json.dumps({"ok": False, "error": str(exc)}) + "\n")
        sys.exit(2)


if __name__ == "__main__":
    _main()
