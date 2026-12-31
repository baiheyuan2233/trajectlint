"""Independent pure-Python reference implementation of TrajectLint's
structured claim-evidence field binding contract (`verify_field_bindings_json`).

Strictly independent from MoonBit (`field_binding.mbt`) and from PocketFlow
(`agent_instrumented.py`). Used for true 3-way shared-input differential testing
against the compiled JS and WasmGC bridges.

Scope notice:
  Deterministic structured field binding ONLY — NOT general natural-language
  fact checking, and does NOT prove internal model attention/usage.
"""

from __future__ import annotations

from datetime import datetime, timezone
import json
import re
import sys
from typing import Any, Dict, List, Optional, Tuple

INT64_MIN = -(1 << 63)
INT64_MAX = (1 << 63) - 1
SAFE_DOUBLE_INT_MAX = 9007199254740991
MAX_JSON_BYTES = 1048576
SCOPE_NOTICE = "structured_field_binding_only_not_general_fact_checking"

_RFC3339_RE = re.compile(
    r"^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?([Zz]|[+-](\d{2}):(\d{2}))$"
)
_INT_STR_RE = re.compile(r"^[+-]?\d+$")
_DEC_STR_RE = re.compile(r"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$")


class _DuplicateKeyError(ValueError):
    pass


def _no_dup_object_pairs_hook(pairs: List[Tuple[str, Any]]) -> Dict[str, Any]:
    out: Dict[str, Any] = {}
    for k, v in pairs:
        if k in out:
            raise _DuplicateKeyError("duplicate_json_key")
        out[k] = v
    return out


def _parse_audit_instant_ns(raw: str) -> Optional[int]:
    """Parse RFC 3339 timestamp to exact integer nanoseconds since Unix epoch."""
    if not isinstance(raw, str):
        return None
    m = _RFC3339_RE.fullmatch(raw)
    if not m:
        return None
    year, month, day = int(m.group(1)), int(m.group(2)), int(m.group(3))
    hour, minute, second = int(m.group(4)), int(m.group(5)), int(m.group(6))
    frac_str = m.group(7) or ""
    nanos = int(frac_str.ljust(9, "0")) if frac_str else 0
    tz_raw = m.group(8)
    if tz_raw in ("Z", "z"):
        offset_sec = 0
    else:
        sign = 1 if tz_raw[0] == "+" else -1
        oh, om = int(m.group(9)), int(m.group(10))
        if oh > 23 or om > 59:
            return None
        offset_sec = sign * (oh * 3600 + om * 60)
    try:
        dt = datetime(year, month, day, hour, minute, second, tzinfo=timezone.utc)
    except ValueError:
        return None
    epoch_sec = int(dt.timestamp()) - offset_sec
    return epoch_sec * 1_000_000_000 + nanos


def _normalize_decimal(mantissa: int, scale: int) -> Tuple[int, int]:
    if mantissa == 0:
        return (0, 0)
    m, s = mantissa, scale
    while s > 0 and m % 10 == 0:
        m //= 10
        s -= 1
    return (m, s)


def _parse_int64_str(raw: str) -> Optional[int]:
    if not _INT_STR_RE.fullmatch(raw):
        return None
    val = int(raw)
    if val < INT64_MIN or val > INT64_MAX:
        return None
    return val


def _parse_decimal_str(raw: str) -> Optional[Tuple[int, int]]:
    if not _DEC_STR_RE.fullmatch(raw):
        return None
    neg = raw[0] == "-"
    body = raw[1:] if raw[0] in "+-" else raw
    if "." in body:
        int_part, frac_part = body.split(".", 1)
        frac_part = frac_part.rstrip("0")
        scale = len(frac_part)
        digits = int_part + frac_part
    else:
        scale = 0
        digits = body
    if not digits:
        return None
    val = -int(digits) if neg else int(digits)
    if val < INT64_MIN or val > INT64_MAX:
        return None
    return _normalize_decimal(val, scale)


def _parse_int64_json_token(raw_token: str, val: Any) -> Optional[int]:
    if isinstance(val, bool):
        return None
    if isinstance(val, str):
        return _parse_int64_str(val)
    if isinstance(val, int):
        if val < INT64_MIN or val > INT64_MAX:
            return None
        return val
    if isinstance(val, float):
        if not raw_token:
            if -SAFE_DOUBLE_INT_MAX <= val <= SAFE_DOUBLE_INT_MAX and int(val) == val:
                return int(val)
            return None
        return _parse_int64_str(raw_token)
    return None


def _values_equal(a: Tuple[str, Any], b: Tuple[str, Any]) -> bool:
    if a[0] != b[0]:
        return False
    if a[0] == "unknown":
        return False
    if a[0] == "decimal":
        m1, s1 = a[1]
        m2, s2 = b[1]
        if s1 < 0 or s2 < 0:
            return False
        return _normalize_decimal(m1, s1) == _normalize_decimal(m2, s2)
    return a[1] == b[1]


def _push_unique(arr: List[str], code: str) -> None:
    if code not in arr:
        arr.append(code)


def _sorted_unique_ids(ids: List[str]) -> Tuple[List[str], bool]:
    seen = set()
    out: List[str] = []
    has_dup = False
    for i in ids:
        if i in seen:
            has_dup = True
        else:
            seen.add(i)
            out.append(i)
    out.sort()
    return out, has_dup


def _rate_bps(numerator: int, denominator: int) -> int:
    if denominator <= 0 or numerator <= 0:
        return 0
    clamped = denominator if numerator > denominator else numerator
    return (clamped * 10000) // denominator


def _parse_typed_fields(raw_fields: Any) -> Tuple[Optional[List[Tuple[str, Tuple[str, Any]]]], Optional[str]]:
    if not isinstance(raw_fields, list):
        return None, "fields_must_be_array"
    out: List[Tuple[str, Tuple[str, Any]]] = []
    for item in raw_fields:
        if not isinstance(item, dict):
            return None, "invalid_field_entry"
        key = item.get("key")
        if not isinstance(key, str) or key == "":
            return None, "invalid_field_key"
        typ = item.get("type")
        if not isinstance(typ, str):
            return None, "invalid_field_type"
        if typ == "int":
            if "value" not in item:
                return None, "missing_field_value"
            v = item["value"]
            if isinstance(v, tuple) and len(v) == 2 and v[0] == "__raw_num__":
                iv = _parse_int64_str(v[1])
            elif isinstance(v, str):
                iv = _parse_int64_str(v)
            elif isinstance(v, int) and not isinstance(v, bool):
                iv = v if INT64_MIN <= v <= INT64_MAX else None
            else:
                iv = None
            if iv is None:
                return None, "invalid_int"
            out.append((key, ("int", iv)))
        elif typ == "decimal":
            v = item.get("value")
            if not isinstance(v, str):
                return None, "invalid_decimal_field"
            dv = _parse_decimal_str(v)
            if dv is None:
                return None, "invalid_decimal"
            out.append((key, ("decimal", dv)))
        elif typ == "bool":
            v = item.get("value")
            if not isinstance(v, bool):
                return None, "invalid_bool_field"
            out.append((key, ("bool", v)))
        elif typ == "enum":
            v = item.get("value")
            if not isinstance(v, str):
                return None, "invalid_enum_field"
            out.append((key, ("enum", v)))
        elif typ == "unknown":
            out.append((key, ("unknown", None)))
        else:
            return None, "unsupported_field_type"
    return out, None


def _parse_str_list(val: Any) -> Optional[List[str]]:
    if not isinstance(val, list):
        return None
    for x in val:
        if not isinstance(x, str):
            return None
    return list(val)


def _validate_required_ids(ids: List[str]) -> bool:
    seen = set()
    for i in ids:
        if i == "" or i in seen:
            return False
        seen.add(i)
    return True


def verify_field_bindings_json_ref(input_json: str) -> Tuple[bool, Optional[Dict[str, Any]], Optional[str]]:
    if not isinstance(input_json, str):
        return False, None, "invalid_json"
    if len(input_json) > MAX_JSON_BYTES or len(input_json.encode("utf-8")) > MAX_JSON_BYTES:
        return False, None, "limit"
    try:
        parsed = json.loads(
            input_json,
            object_pairs_hook=_no_dup_object_pairs_hook,
            parse_int=lambda s: ("__raw_num__", s),
            parse_float=lambda s: ("__raw_num__", s),
        )
    except _DuplicateKeyError:
        return False, None, "duplicate_json_key"
    except Exception:
        return False, None, "invalid_json"

    if not isinstance(parsed, dict):
        return False, None, "root_must_be_object"

    answer_at = parsed.get("answer_at")
    if not isinstance(answer_at, str):
        return False, None, "missing_answer_at"

    req_ids_opt: Optional[List[str]] = None
    if "required_claim_ids" in parsed:
        ids = _parse_str_list(parsed["required_claim_ids"])
        if ids is None or not _validate_required_ids(ids):
            return False, None, "invalid_required_claim_ids"
        req_ids_opt = ids

    has_req_total = "required_claims_total" in parsed
    req_total_val = 0
    if has_req_total:
        v = parsed["required_claims_total"]
        if isinstance(v, tuple) and len(v) == 2 and v[0] == "__raw_num__":
            iv = _parse_int64_str(v[1])
        elif isinstance(v, str):
            iv = _parse_int64_str(v)
        else:
            iv = None
        if iv is None or iv < 0 or iv > 100000:
            return False, None, "invalid_required_claims_total"
        req_total_val = iv

    if req_ids_opt is not None and has_req_total and req_total_val != len(req_ids_opt):
        return False, None, "required_claims_total_mismatch"

    has_unparsed_raw = parsed.get("has_unparsed_factual_text", False)
    if not isinstance(has_unparsed_raw, bool):
        return False, None, "invalid_has_unparsed_factual_text"
    has_unparsed = has_unparsed_raw

    raw_cits = parsed.get("citations")
    if not isinstance(raw_cits, list):
        return False, None, "missing_citations"
    citations: List[Dict[str, Any]] = []
    for item in raw_cits:
        if not isinstance(item, dict):
            return False, None, "invalid_citation_obj"
        cid = item.get("claim_id")
        role = item.get("role")
        cids = _parse_str_list(item.get("call_ids")) if "call_ids" in item else None
        if not isinstance(cid, str):
            return False, None, "invalid_citation_claim_id"
        if not isinstance(role, str):
            return False, None, "invalid_citation_role"
        if cids is None:
            return False, None, "missing_citation_call_ids"
        citations.append({"claim_id": cid, "role": role, "call_ids": cids})

    raw_asses = parsed.get("assertions")
    if not isinstance(raw_asses, list):
        return False, None, "missing_assertions"
    assertions: List[Dict[str, Any]] = []
    for item in raw_asses:
        if not isinstance(item, dict):
            return False, None, "invalid_assertion_obj"
        cid = item.get("claim_id")
        cids = _parse_str_list(item.get("call_ids")) if "call_ids" in item else None
        if not isinstance(cid, str):
            return False, None, "invalid_assertion_claim_id"
        if cids is None:
            return False, None, "missing_assertion_call_ids"
        if "expected_fields" not in item:
            return False, None, "missing_expected_fields"
        fields, err = _parse_typed_fields(item["expected_fields"])
        if err is not None or fields is None:
            return False, None, err
        assertions.append({"claim_id": cid, "call_ids": cids, "expected_fields": fields})

    raw_ev = parsed.get("evidence")
    if not isinstance(raw_ev, list):
        return False, None, "missing_evidence"
    evidence: List[Dict[str, Any]] = []
    for item in raw_ev:
        if not isinstance(item, dict):
            return False, None, "invalid_evidence_obj"
        cid = item.get("call_id")
        status = item.get("status")
        if not isinstance(cid, str):
            return False, None, "invalid_evidence_call_id"
        if not isinstance(status, str):
            return False, None, "invalid_evidence_status"
        if "delivered_at" in item:
            if not isinstance(item["delivered_at"], str):
                return False, None, "invalid_evidence_delivered_at"
            delivered_at = item["delivered_at"]
        else:
            delivered_at = ""
        if "fields" not in item:
            return False, None, "missing_evidence_fields"
        fields, err = _parse_typed_fields(item["fields"])
        if err is not None or fields is None:
            return False, None, err
        evidence.append({"call_id": cid, "status": status, "delivered_at": delivered_at, "fields": fields})

    report = _verify_impl(answer_at, req_total_val, req_ids_opt, has_unparsed, citations, assertions, evidence)
    return True, report, None


def _verify_impl(
    answer_at: str,
    req_total_raw: int,
    req_ids_opt: Optional[List[str]],
    has_unparsed: bool,
    citations: List[Dict[str, Any]],
    assertions: List[Dict[str, Any]],
    evidence: List[Dict[str, Any]],
) -> Dict[str, Any]:
    temporal_ok = True
    citation_ok = True
    value_ok = True
    unv_global: List[str] = []
    mis_global: List[str] = []
    claim_results: List[Dict[str, Any]] = []

    denom_valid = True
    req_total = 0
    denominator_mode = "zero_or_invalid"
    req_id_set = set()
    if req_ids_opt is not None:
        if not _validate_required_ids(req_ids_opt):
            denom_valid = False
            citation_ok = False
            _push_unique(mis_global, "invalid_required_claim_ids")
        else:
            req_total = len(req_ids_opt)
            if req_total > 0:
                denominator_mode = "explicit_required_ids"
                req_id_set = set(req_ids_opt)
    else:
        if req_total_raw < 0:
            denom_valid = False
            value_ok = False
            _push_unique(mis_global, "negative_required_claims_total")
        else:
            req_total = req_total_raw
            if req_total > 0:
                denominator_mode = "count_only_inferred"

    ans_ns = _parse_audit_instant_ns(answer_at)
    if ans_ns is None:
        temporal_ok = False
        _push_unique(unv_global, "missing_or_invalid_answer_timestamp")

    if has_unparsed:
        value_ok = False
        _push_unique(mis_global, "unparsed_factual_text")

    ev_map: Dict[str, Dict[str, Any]] = {}
    dup_ev_ids = set()
    ev_bad_key = set()
    ev_neg_scale = set()
    for ev in evidence:
        cid = ev["call_id"]
        if cid == "":
            temporal_ok = False
            _push_unique(mis_global, "empty_evidence_call_id")
            continue
        rec_bad = False
        rec_neg = False
        for k, v in ev["fields"]:
            if k == "":
                rec_bad = True
                value_ok = False
                _push_unique(mis_global, "empty_field_key")
            if v[0] == "decimal" and v[1][1] < 0:
                rec_neg = True
                value_ok = False
                _push_unique(mis_global, "negative_decimal_scale")
        if cid in ev_map:
            dup_ev_ids.add(cid)
        else:
            ev_map[cid] = ev
        if rec_bad:
            ev_bad_key.add(cid)
        if rec_neg:
            ev_neg_scale.add(cid)

    all_keys: List[str] = []
    key_seen = set()
    ass_by_key: Dict[str, List[Dict[str, Any]]] = {}
    ass_pos_by_key: Dict[str, List[int]] = {}
    empty_claim_entries = 0
    for idx, a in enumerate(assertions):
        cid = a["claim_id"]
        if cid == "":
            citation_ok = False
            empty_claim_entries += 1
            _push_unique(mis_global, "empty_assertion_claim_id")
            for k, v in a["expected_fields"]:
                if k == "":
                    value_ok = False
                    _push_unique(mis_global, "empty_field_key")
                if v[0] == "decimal" and v[1][1] < 0:
                    value_ok = False
                    _push_unique(mis_global, "negative_decimal_scale")
            continue
        if cid not in key_seen:
            key_seen.add(cid)
            all_keys.append(cid)
        ass_by_key.setdefault(cid, []).append(a)
        ass_pos_by_key.setdefault(cid, []).append(idx + 1)

    cit_by_key: Dict[str, List[Dict[str, Any]]] = {}
    cit_pos_by_key: Dict[str, List[int]] = {}
    for idx, c in enumerate(citations):
        cid = c["claim_id"]
        if cid == "":
            citation_ok = False
            empty_claim_entries += 1
            _push_unique(mis_global, "empty_citation_claim_id")
            continue
        if cid not in key_seen:
            key_seen.add(cid)
            all_keys.append(cid)
        cit_by_key.setdefault(cid, []).append(c)
        cit_pos_by_key.setdefault(cid, []).append(idx + 1)

    if not citations and not assertions and not has_unparsed and denom_valid and not mis_global:
        deferred = req_total
        abs_bps = 10000 if req_total > 0 else 0
        verdict = "ALL_DEFERRED" if temporal_ok else "UNVERIFIABLE"
        unv_global.sort()
        return {
            "verdict": verdict,
            "temporal_available_ok": temporal_ok,
            "citation_matching_ok": True,
            "value_consistency_ok": True,
            "required_claims_total": req_total,
            "denominator_mode": denominator_mode,
            "answered_claims": 0,
            "verified_claims": 0,
            "mismatched_claims": 0,
            "unverifiable_claims": 0,
            "deferred_claims": deferred,
            "task_completion_rate_bps": 0,
            "abstention_rate_bps": abs_bps,
            "unverifiable_reasons": unv_global,
            "mismatch_reasons": [],
            "claim_results": [],
            "scope_notice": SCOPE_NOTICE,
        }

    if not assertions and (citations or has_unparsed):
        citation_ok = False
        value_ok = False
        _push_unique(mis_global, "empty_assertions_with_nonempty_answer")
    if not citations and (assertions or has_unparsed):
        citation_ok = False
        _push_unique(mis_global, "missing_actual_citations")

    verified = 0
    req_verified = 0
    req_answered = 0
    mismatched = 0
    unverifiable = 0

    for i, key in enumerate(all_keys):
        cits = cit_by_key.get(key, [])
        asses = ass_by_key.get(key, [])
        ass_positions = ass_pos_by_key.get(key, [])
        cit_positions = cit_pos_by_key.get(key, [])
        assertion_pos = ass_positions[0] if ass_positions else None
        citation_pos = cit_positions[0] if cit_positions else None
        claim_pos = assertion_pos if assertion_pos is not None else (citation_pos if citation_pos is not None else i + 1)

        c_temp_ok = ans_ns is not None
        c_cit_ok = True
        c_val_ok = True
        c_unv: List[str] = []
        c_mis: List[str] = []

        if not cits:
            c_cit_ok = False
            _push_unique(c_mis, "missing_citation_entry")
        if not asses:
            c_cit_ok = False
            _push_unique(c_mis, "missing_assertion_entry")
        if len(cits) > 1:
            c_cit_ok = False
            _push_unique(c_mis, "duplicate_citation_claim_id")
        if len(asses) > 1:
            c_cit_ok = False
            c_val_ok = False
            _push_unique(c_mis, "duplicate_assertion_claim_id")

        merged_ev_fields: Dict[str, Tuple[str, Any]] = {}
        conflicting_ev_keys = set()
        dup_ev_field_keys = set()
        all_cit_call_ids: List[str] = []

        for cit in cits:
            if cit["role"] != "supporting":
                c_cit_ok = False
                _push_unique(c_mis, "non_supporting_citation_role")
            if not cit["call_ids"]:
                c_cit_ok = False
                _push_unique(c_mis, "empty_citation_call_ids")
            cit_sorted, cit_dup = _sorted_unique_ids(cit["call_ids"])
            if cit_dup:
                c_cit_ok = False
                _push_unique(c_mis, "duplicate_call_id_in_citation")
            for cid in cit_sorted:
                if cid not in all_cit_call_ids:
                    all_cit_call_ids.append(cid)
            for ass in asses:
                ass_sorted, ass_dup = _sorted_unique_ids(ass["call_ids"])
                if ass_dup:
                    c_cit_ok = False
                    _push_unique(c_mis, "duplicate_call_id_in_assertion")
                if cit_sorted != ass_sorted:
                    c_cit_ok = False
                    _push_unique(c_mis, "citation_assertion_call_ids_mismatch")
        all_cit_call_ids.sort()

        for cid in all_cit_call_ids:
            if cid == "":
                c_cit_ok = False
                _push_unique(c_mis, "empty_evidence_call_id")
                continue
            if cid in dup_ev_ids:
                c_temp_ok = False
                _push_unique(c_unv, "ambiguous_duplicate_call_id")
                continue
            ev = ev_map.get(cid)
            if ev is None:
                c_temp_ok = False
                _push_unique(c_mis, "missing_evidence_record")
                continue
            if ev["status"] != "success":
                c_temp_ok = False
                _push_unique(c_mis, "non_success_evidence")
                continue
            if ev["delivered_at"] == "":
                c_temp_ok = False
                _push_unique(c_unv, "missing_delivered_at")
                continue
            del_ns = _parse_audit_instant_ns(ev["delivered_at"])
            if del_ns is None:
                c_temp_ok = False
                _push_unique(c_unv, "invalid_delivered_at")
            elif ans_ns is not None and del_ns > ans_ns:
                c_temp_ok = False
                _push_unique(c_mis, "delivered_after_answer")
            if cid in ev_bad_key:
                c_val_ok = False
                _push_unique(c_mis, "empty_field_key")
            if cid in ev_neg_scale:
                c_val_ok = False
                _push_unique(c_mis, "negative_decimal_scale")
            seen_in_rec = set()
            for fk, fv in ev["fields"]:
                if fk == "":
                    continue
                if fv[0] == "decimal" and fv[1][1] < 0:
                    conflicting_ev_keys.add(fk)
                    continue
                if fk in seen_in_rec:
                    c_val_ok = False
                    dup_ev_field_keys.add(fk)
                    conflicting_ev_keys.add(fk)
                    _push_unique(c_mis, "duplicate_evidence_field_key")
                    continue
                seen_in_rec.add(fk)
                if fk not in merged_ev_fields:
                    merged_ev_fields[fk] = fv
                else:
                    prev = merged_ev_fields[fk]
                    if prev[0] == "unknown" or fv[0] == "unknown":
                        merged_ev_fields[fk] = ("unknown", None)
                        conflicting_ev_keys.add(fk)
                    elif not _values_equal(prev, fv):
                        conflicting_ev_keys.add(fk)

        for ass in asses:
            if not ass["expected_fields"]:
                c_val_ok = False
                _push_unique(c_unv, "empty_expected_fields")
            seen_exp = set()
            for ek, ev_val_exp in ass["expected_fields"]:
                if ek == "":
                    c_val_ok = False
                    _push_unique(c_mis, "empty_field_key")
                    continue
                if ev_val_exp[0] == "decimal" and ev_val_exp[1][1] < 0:
                    c_val_ok = False
                    _push_unique(c_mis, "negative_decimal_scale")
                    continue
                if ek in seen_exp:
                    c_val_ok = False
                    _push_unique(c_mis, "duplicate_expected_field_key")
                    continue
                seen_exp.add(ek)
                if ev_val_exp[0] == "unknown":
                    c_val_ok = False
                    _push_unique(c_unv, "assertion_field_unknown")
                    continue
                if ek in dup_ev_field_keys:
                    c_val_ok = False
                    _push_unique(c_mis, "duplicate_evidence_field_key")
                    continue
                if ek in conflicting_ev_keys:
                    c_val_ok = False
                    if merged_ev_fields.get(ek, (None, None))[0] == "unknown":
                        _push_unique(c_unv, "evidence_field_unknown")
                    else:
                        _push_unique(c_mis, "cross_evidence_field_conflict")
                    continue
                if ek not in merged_ev_fields:
                    c_val_ok = False
                    _push_unique(c_mis, "missing_evidence_field")
                elif merged_ev_fields[ek][0] == "unknown":
                    c_val_ok = False
                    _push_unique(c_unv, "evidence_field_unknown")
                elif not _values_equal(ev_val_exp, merged_ev_fields[ek]):
                    c_val_ok = False
                    _push_unique(c_mis, "field_value_mismatch")

        c_unv.sort()
        c_mis.sort()
        if not c_temp_ok:
            temporal_ok = False
        if not c_cit_ok:
            citation_ok = False
        if not c_val_ok:
            value_ok = False
        for u in c_unv:
            _push_unique(unv_global, u)
        for m in c_mis:
            _push_unique(mis_global, m)

        is_req = key in req_id_set
        if is_req:
            req_answered += 1

        is_claim_verified = c_temp_ok and c_cit_ok and c_val_ok and not c_unv and not c_mis
        if is_claim_verified:
            verified += 1
            if is_req:
                req_verified += 1
        elif c_mis:
            mismatched += 1
        else:
            unverifiable += 1

        claim_results.append({
            "claim_pos": claim_pos,
            "assertion_pos": assertion_pos,
            "citation_pos": citation_pos,
            "assertion_positions": ass_positions,
            "citation_positions": cit_positions,
            "temporal_available": c_temp_ok,
            "citation_matched": c_cit_ok,
            "value_consistent": c_val_ok,
            "unverifiable_reasons": c_unv,
            "mismatch_reasons": c_mis,
        })

    answered_claims = len(all_keys)
    deferred = 0
    completion_bps = 0
    abstention_bps = 0

    if denom_valid and req_total > 0:
        if req_ids_opt is not None:
            deferred = 0 if has_unparsed else (req_total - req_answered)
            eff_verified = (req_verified - empty_claim_entries) if req_verified > empty_claim_entries else 0
            completion_bps = _rate_bps(eff_verified, req_total)
            abstention_bps = _rate_bps(deferred, req_total)
        else:
            deferred = 0 if (has_unparsed or answered_claims >= req_total) else (req_total - answered_claims)
            non_verified_penalty = mismatched + unverifiable + empty_claim_entries
            max_req_verified = (req_total - non_verified_penalty) if req_total > non_verified_penalty else 0
            eff_verified = verified if verified < max_req_verified else max_req_verified
            completion_bps = _rate_bps(eff_verified, req_total)
            abstention_bps = _rate_bps(deferred, req_total)

    unv_global.sort()
    mis_global.sort()

    if temporal_ok and citation_ok and value_ok and mismatched == 0 and unverifiable == 0 and not mis_global and not unv_global:
        verdict = "VERIFIED"
    elif mis_global or mismatched > 0:
        verdict = "MISMATCH"
    else:
        verdict = "UNVERIFIABLE"

    return {
        "verdict": verdict,
        "temporal_available_ok": temporal_ok,
        "citation_matching_ok": citation_ok,
        "value_consistency_ok": value_ok,
        "required_claims_total": req_total,
        "denominator_mode": denominator_mode,
        "answered_claims": answered_claims,
        "verified_claims": verified,
        "mismatched_claims": mismatched,
        "unverifiable_claims": unverifiable,
        "deferred_claims": deferred,
        "task_completion_rate_bps": completion_bps,
        "abstention_rate_bps": abstention_bps,
        "unverifiable_reasons": unv_global,
        "mismatch_reasons": mis_global,
        "claim_results": claim_results,
        "scope_notice": SCOPE_NOTICE,
    }


def _main() -> None:
    if "--batch-jsonl" in sys.argv[1:]:
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            item = json.loads(line)
            case_id = item["case_id"]
            ok, report, err = verify_field_bindings_json_ref(item["payload_json"])
            sys.stdout.write(json.dumps({"case_id": case_id, "accepted": ok, "error": err, "report": report}) + "\n")
        return
    raw = sys.stdin.read()
    ok, report, err = verify_field_bindings_json_ref(raw)
    sys.stdout.write(json.dumps({"accepted": ok, "error": err, "report": report}) + "\n")


if __name__ == "__main__":
    _main()
