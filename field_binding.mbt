///|
/// Pure MoonBit structured claim-evidence field binding verifier.
///
/// Epistemic scope notice:
///   Verifies typed field consistency (`int`, fixed-point `decimal`, `bool`,
///   `enum`, `unknown`), explicit citation binding (`claim_id`, `role`, exact
///   `call_ids` set), and temporal delivery (`delivered_at <= answer_at`) for
///   pre-parsed structured records. Does NOT perform general natural-language
///   fact checking, and field consistency alone does NOT prove a model
///   internally attended to the evidence.
///
/// Privacy contract:
///   Reports emit ONLY anonymous 1-based coordinates, counts, booleans,
///   verdict strings, and fixed reason codes — NEVER raw call IDs, claim IDs,
///   timestamps, or field values.

///|
#derive(Eq, Debug)
pub(all) enum TypedFieldValue {
  IntVal(Int64)
  DecimalVal(Int64, Int32)
  BoolVal(Bool)
  EnumVal(String)
  Unknown
}

///|
#derive(Eq, Debug)
pub(all) struct TypedField {
  key : String
  value : TypedFieldValue
}

///|
#derive(Eq, Debug)
pub(all) struct EvidenceRecord {
  call_id : String
  status : String
  delivered_at : String
  fields : Array[TypedField]
}

///|
#derive(Eq, Debug)
pub(all) struct CitationBinding {
  claim_id : String
  role : String
  call_ids : Array[String]
}

///|
#derive(Eq, Debug)
pub(all) struct ClaimAssertion {
  claim_id : String
  call_ids : Array[String]
  expected_fields : Array[TypedField]
}

///|
#derive(Eq, Debug)
pub(all) struct AnswerFieldCheckInput {
  answer_at : String
  required_claims_total : Int32
  has_unparsed_factual_text : Bool
  citations : Array[CitationBinding]
  assertions : Array[ClaimAssertion]
  evidence : Array[EvidenceRecord]
}

///|
#derive(ToJson, Eq, Debug)
pub struct ClaimFieldCheckResult {
  claim_pos : Int32
  temporal_available : Bool
  citation_matched : Bool
  value_consistent : Bool
  unverifiable_reasons : Array[String]
  mismatch_reasons : Array[String]
}

///|
#derive(ToJson, Eq, Debug)
pub struct FieldBindingReport {
  verdict : String
  temporal_available_ok : Bool
  citation_matching_ok : Bool
  value_consistency_ok : Bool
  required_claims_total : Int32
  verified_claims : Int32
  mismatched_claims : Int32
  unverifiable_claims : Int32
  deferred_claims : Int32
  task_completion_rate_bps : Int32
  abstention_rate_bps : Int32
  unverifiable_reasons : Array[String]
  mismatch_reasons : Array[String]
  claim_results : Array[ClaimFieldCheckResult]
  scope_notice : String
}

///|
fn fb_push_unique(arr : Array[String], code : String) -> Unit {
  if !arr.contains(code) {
    arr.push(code)
  }
}

///|
/// Normalize a fixed-point decimal `(mantissa, scale)` by stripping trailing
/// decimal zeros so `DecimalVal(89L, 0)` equals `DecimalVal(8900L, 2)` and
/// `DecimalVal(0L, 3)` equals `DecimalVal(0L, 0)`.
fn fb_normalize_decimal(mantissa : Int64, scale : Int32) -> (Int64, Int32) {
  if mantissa == 0L {
    return (0L, 0)
  }
  let mut m = mantissa
  let mut s = if scale < 0 { 0 } else { scale }
  while s > 0 && m % 10L == 0L {
    m = m / 10L
    s = s - 1
  }
  (m, s)
}

///|
fn fb_values_equal(a : TypedFieldValue, b : TypedFieldValue) -> Bool {
  match (a, b) {
    (IntVal(x), IntVal(y)) => x == y
    (DecimalVal(m1, s1), DecimalVal(m2, s2)) =>
      fb_normalize_decimal(m1, s1) == fb_normalize_decimal(m2, s2)
    (BoolVal(x), BoolVal(y)) => x == y
    (EnumVal(x), EnumVal(y)) => x == y
    _ => false
  }
}

///|
fn fb_sorted_unique_ids(ids : Array[String]) -> (Array[String], Bool) {
  let out : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  let mut has_dup = false
  for id in ids {
    if seen.contains(id) {
      has_dup = true
    } else {
      seen.set(id, true)
      out.push(id)
    }
  }
  out.sort()
  (out, has_dup)
}

///|
fn fb_string_arrays_eq(a : Array[String], b : Array[String]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i = 0; i < a.length(); i = i + 1 {
    if a[i] != b[i] {
      return false
    }
  }
  true
}

///|
/// Verify structured claim-evidence bindings for a single assistant answer.
pub fn verify_field_bindings(
  input : AnswerFieldCheckInput,
) -> FieldBindingReport {
  let scope_notice = "structured_field_binding_only_not_general_fact_checking"
  let req_total = if input.required_claims_total < 0 {
    0
  } else {
    input.required_claims_total
  }
  let mut temporal_ok = true
  let mut citation_ok = true
  let mut value_ok = true
  let unv_global : Array[String] = []
  let mis_global : Array[String] = []
  let claim_results : Array[ClaimFieldCheckResult] = []

  let ans_inst : AuditInstant? = match parse_audit_instant(input.answer_at) {
    Ok(t) => Some(t)
    Err(_) => {
      temporal_ok = false
      fb_push_unique(unv_global, "missing_or_invalid_answer_timestamp")
      None
    }
  }

  if input.has_unparsed_factual_text {
    value_ok = false
    fb_push_unique(mis_global, "unparsed_factual_text")
  }

  // Index evidence by call_id (detecting duplicates)
  let ev_map : Map[String, EvidenceRecord] = Map([])
  let dup_ev_ids : Map[String, Bool] = Map([])
  for ev in input.evidence {
    if ev.call_id == "" {
      continue
    }
    if ev_map.contains(ev.call_id) {
      dup_ev_ids.set(ev.call_id, true)
    } else {
      ev_map.set(ev.call_id, ev)
    }
  }

  // Map actual citations by non-empty claim_id (reject duplicates)
  let cit_map : Map[String, CitationBinding] = Map([])
  for c in input.citations {
    if c.claim_id == "" {
      citation_ok = false
      fb_push_unique(mis_global, "empty_citation_claim_id")
      continue
    }
    if cit_map.contains(c.claim_id) {
      citation_ok = false
      fb_push_unique(mis_global, "duplicate_citation_claim_id")
      continue
    }
    cit_map.set(c.claim_id, c)
  }

  // Map assertions by non-empty claim_id (reject duplicates)
  let ass_map : Map[String, ClaimAssertion] = Map([])
  for a in input.assertions {
    if a.claim_id == "" {
      citation_ok = false
      fb_push_unique(mis_global, "empty_assertion_claim_id")
      continue
    }
    if ass_map.contains(a.claim_id) {
      citation_ok = false
      fb_push_unique(mis_global, "duplicate_assertion_claim_id")
      continue
    }
    ass_map.set(a.claim_id, a)
  }

  // Legitimate ALL_DEFERRED when no factual text, no citations, no assertions, and no parse errors
  if input.citations.is_empty() &&
    input.assertions.is_empty() &&
    !input.has_unparsed_factual_text {
    let deferred = req_total
    let comp_bps = 0
    let abs_bps = if req_total > 0 { 10000 } else { 0 }
    let verdict = if temporal_ok { "ALL_DEFERRED" } else { "UNVERIFIABLE" }
    return {
      verdict,
      temporal_available_ok: temporal_ok,
      citation_matching_ok: true,
      value_consistency_ok: true,
      required_claims_total: req_total,
      verified_claims: 0,
      mismatched_claims: 0,
      unverifiable_claims: 0,
      deferred_claims: deferred,
      task_completion_rate_bps: comp_bps,
      abstention_rate_bps: abs_bps,
      unverifiable_reasons: unv_global,
      mismatch_reasons: [],
      claim_results: [],
      scope_notice,
    }
  }

  if input.assertions.is_empty() &&
    (!input.citations.is_empty() || input.has_unparsed_factual_text) {
    citation_ok = false
    value_ok = false
    fb_push_unique(mis_global, "empty_assertions_with_nonempty_answer")
  }
  if input.citations.is_empty() &&
    (!input.assertions.is_empty() || input.has_unparsed_factual_text) {
    citation_ok = false
    fb_push_unique(mis_global, "missing_actual_citations")
  }

  // Collect union of claim IDs in sorted deterministic order
  let key_seen : Map[String, Bool] = Map([])
  let all_keys : Array[String] = []
  for k, _ in cit_map {
    if !key_seen.contains(k) {
      key_seen.set(k, true)
      all_keys.push(k)
    }
  }
  for k, _ in ass_map {
    if !key_seen.contains(k) {
      key_seen.set(k, true)
      all_keys.push(k)
    }
  }
  all_keys.sort()

  let mut verified = 0
  let mut mismatched = 0
  let mut unverifiable = 0

  for i = 0; i < all_keys.length(); i = i + 1 {
    let key = all_keys[i]
    let mut c_temp_ok = ans_inst is Some(_)
    let mut c_cit_ok = true
    let mut c_val_ok = true
    let c_unv : Array[String] = []
    let c_mis : Array[String] = []

    let cit_opt = cit_map.get(key)
    let ass_opt = ass_map.get(key)

    if cit_opt is None {
      c_cit_ok = false
      fb_push_unique(c_mis, "missing_citation_entry")
    }
    if ass_opt is None {
      c_cit_ok = false
      fb_push_unique(c_mis, "missing_assertion_entry")
    }

    // Gather evidence fields across actual cited call_ids
    let merged_ev_fields : Map[String, TypedFieldValue] = Map([])
    let conflicting_ev_keys : Map[String, Bool] = Map([])

    match cit_opt {
      Some(cit) => {
        if cit.role != "supporting" {
          c_cit_ok = false
          fb_push_unique(c_mis, "non_supporting_citation_role")
        }
        if cit.call_ids.is_empty() {
          c_cit_ok = false
          fb_push_unique(c_mis, "empty_citation_call_ids")
        }
        let (cit_sorted, cit_dup) = fb_sorted_unique_ids(cit.call_ids)
        if cit_dup {
          c_cit_ok = false
          fb_push_unique(c_mis, "duplicate_call_id_in_citation")
        }
        match ass_opt {
          Some(ass) => {
            let (ass_sorted, ass_dup) = fb_sorted_unique_ids(ass.call_ids)
            if ass_dup {
              c_cit_ok = false
              fb_push_unique(c_mis, "duplicate_call_id_in_assertion")
            }
            if !fb_string_arrays_eq(cit_sorted, ass_sorted) {
              c_cit_ok = false
              fb_push_unique(c_mis, "citation_assertion_call_ids_mismatch")
            }
          }
          None => ()
        }
        for cid in cit_sorted {
          if dup_ev_ids.contains(cid) {
            c_temp_ok = false
            fb_push_unique(c_unv, "ambiguous_duplicate_call_id")
            continue
          }
          match ev_map.get(cid) {
            None => {
              c_temp_ok = false
              fb_push_unique(c_mis, "missing_evidence_record")
            }
            Some(ev) => {
              if ev.status != "success" {
                c_temp_ok = false
                fb_push_unique(c_mis, "non_success_evidence")
                continue
              }
              if ev.delivered_at == "" {
                c_temp_ok = false
                fb_push_unique(c_unv, "missing_delivered_at")
                continue
              }
              match (parse_audit_instant(ev.delivered_at), ans_inst) {
                (Ok(t_del), Some(t_ans)) =>
                  if t_del > t_ans {
                    c_temp_ok = false
                    fb_push_unique(c_mis, "delivered_after_answer")
                  }
                (Err(_), _) => {
                  c_temp_ok = false
                  fb_push_unique(c_unv, "invalid_delivered_at")
                }
                _ => ()
              }
              for f in ev.fields {
                match merged_ev_fields.get(f.key) {
                  None => merged_ev_fields.set(f.key, f.value)
                  Some(prev) =>
                    if prev is Unknown || f.value is Unknown {
                      merged_ev_fields.set(f.key, Unknown)
                      conflicting_ev_keys.set(f.key, true)
                    } else if !fb_values_equal(prev, f.value) {
                      conflicting_ev_keys.set(f.key, true)
                    }
                }
              }
            }
          }
        }
      }
      None => ()
    }

    match ass_opt {
      Some(ass) => {
        if ass.expected_fields.is_empty() {
          c_val_ok = false
          fb_push_unique(c_unv, "empty_expected_fields")
        }
        let seen_exp : Map[String, Bool] = Map([])
        for ef in ass.expected_fields {
          if seen_exp.contains(ef.key) {
            c_val_ok = false
            fb_push_unique(c_mis, "duplicate_expected_field_key")
            continue
          }
          seen_exp.set(ef.key, true)
          if ef.value is Unknown {
            c_val_ok = false
            fb_push_unique(c_unv, "assertion_field_unknown")
            continue
          }
          if conflicting_ev_keys.contains(ef.key) {
            c_val_ok = false
            match merged_ev_fields.get(ef.key) {
              Some(Unknown) => fb_push_unique(c_unv, "evidence_field_unknown")
              _ => fb_push_unique(c_mis, "cross_evidence_field_conflict")
            }
            continue
          }
          match merged_ev_fields.get(ef.key) {
            None => {
              c_val_ok = false
              fb_push_unique(c_unv, "missing_evidence_field")
            }
            Some(Unknown) => {
              c_val_ok = false
              fb_push_unique(c_unv, "evidence_field_unknown")
            }
            Some(ev_val) =>
              if !fb_values_equal(ef.value, ev_val) {
                c_val_ok = false
                fb_push_unique(c_mis, "field_value_mismatch")
              }
          }
        }
      }
      None => ()
    }

    if !c_temp_ok {
      temporal_ok = false
    }
    if !c_cit_ok {
      citation_ok = false
    }
    if !c_val_ok {
      value_ok = false
    }
    for u in c_unv {
      fb_push_unique(unv_global, u)
    }
    for m in c_mis {
      fb_push_unique(mis_global, m)
    }

    if c_temp_ok && c_cit_ok && c_val_ok && c_unv.is_empty() && c_mis.is_empty() {
      verified = verified + 1
    } else if !c_mis.is_empty() {
      mismatched = mismatched + 1
    } else {
      unverifiable = unverifiable + 1
    }

    claim_results.push({
      claim_pos: i + 1,
      temporal_available: c_temp_ok,
      citation_matched: c_cit_ok,
      value_consistent: c_val_ok,
      unverifiable_reasons: c_unv,
      mismatch_reasons: c_mis,
    })
  }

  let effective_total = if req_total > verified { req_total } else { verified }
  let deferred = if effective_total > all_keys.length() {
    effective_total - all_keys.length()
  } else {
    0
  }
  let completion_bps = if req_total > 0 {
    let clamped = if verified > req_total { req_total } else { verified }
    (clamped.to_int64() * 10000L / req_total.to_int64()).to_int()
  } else {
    0
  }
  let abstention_bps = if req_total > 0 { 10000 - completion_bps } else { 0 }

  let verdict = if temporal_ok &&
    citation_ok &&
    value_ok &&
    mismatched == 0 &&
    unverifiable == 0 &&
    mis_global.is_empty() &&
    unv_global.is_empty() {
    "VERIFIED"
  } else if !mis_global.is_empty() || mismatched > 0 {
    "MISMATCH"
  } else {
    "UNVERIFIABLE"
  }

  {
    verdict,
    temporal_available_ok: temporal_ok,
    citation_matching_ok: citation_ok,
    value_consistency_ok: value_ok,
    required_claims_total: req_total,
    verified_claims: verified,
    mismatched_claims: mismatched,
    unverifiable_claims: unverifiable,
    deferred_claims: deferred,
    task_completion_rate_bps: completion_bps,
    abstention_rate_bps: abstention_bps,
    unverifiable_reasons: unv_global,
    mismatch_reasons: mis_global,
    claim_results,
    scope_notice,
  }
}

///|
fn fb_parse_decimal_str(raw : String) -> Result[TypedFieldValue, String] {
  let chars = raw.to_array()
  if chars.is_empty() {
    return Err("empty_decimal")
  }
  let mut idx = 0
  let mut neg = false
  if chars[0] == '-' {
    neg = true
    idx = 1
  } else if chars[0] == '+' {
    idx = 1
  }
  if idx >= chars.length() {
    return Err("invalid_decimal")
  }
  let mut mantissa = 0L
  let mut scale = 0
  let mut saw_dot = false
  let mut digits = 0
  while idx < chars.length() {
    let ch = chars[idx]
    if ch == '.' {
      if saw_dot {
        return Err("invalid_decimal")
      }
      saw_dot = true
    } else if ch >= '0' && ch <= '9' {
      let d = (ch.to_int() - '0'.to_int()).to_int64()
      if mantissa > (9223372036854775807L - d) / 10L {
        return Err("decimal_overflow")
      }
      mantissa = mantissa * 10L + d
      digits = digits + 1
      if saw_dot {
        scale = scale + 1
      }
    } else {
      return Err("invalid_decimal")
    }
    idx = idx + 1
  }
  if digits == 0 {
    return Err("invalid_decimal")
  }
  let signed = if neg { -mantissa } else { mantissa }
  let (nm, ns) = fb_normalize_decimal(signed, scale)
  Ok(DecimalVal(nm, ns))
}

///|
fn fb_parse_int64_json(j : Json) -> Result[Int64, String] {
  match j {
    Number(n, repr~) =>
      match repr {
        Some(raw) =>
          match fb_parse_decimal_str(raw) {
            Ok(DecimalVal(m, 0)) => Ok(m)
            _ => Err("invalid_int")
          }
        None => {
          let i = n.to_int64()
          if i.to_double() == n {
            Ok(i)
          } else {
            Err("invalid_int")
          }
        }
      }
    String(s) =>
      match fb_parse_decimal_str(s) {
        Ok(DecimalVal(m, 0)) => Ok(m)
        _ => Err("invalid_int")
      }
    _ => Err("invalid_int")
  }
}

///|
fn fb_parse_typed_fields(j : Json) -> Result[Array[TypedField], String] {
  let out : Array[TypedField] = []
  match j {
    Array(items) =>
      for item in items {
        match item {
          Object(m) => {
            let key = match m.get("key") {
              Some(String(s)) if s != "" => s
              _ => return Err("invalid_field_key")
            }
            let typ = match m.get("type") {
              Some(String(s)) => s
              _ => return Err("invalid_field_type")
            }
            let value : TypedFieldValue = match typ {
              "int" =>
                match m.get("value") {
                  Some(v) =>
                    match fb_parse_int64_json(v) {
                      Ok(x) => IntVal(x)
                      Err(e) => return Err(e)
                    }
                  None => return Err("missing_field_value")
                }
              "decimal" =>
                match m.get("value") {
                  Some(String(s)) =>
                    match fb_parse_decimal_str(s) {
                      Ok(dv) => dv
                      Err(e) => return Err(e)
                    }
                  _ => return Err("invalid_decimal_field")
                }
              "bool" =>
                match m.get("value") {
                  Some(True) => BoolVal(true)
                  Some(False) => BoolVal(false)
                  _ => return Err("invalid_bool_field")
                }
              "enum" =>
                match m.get("value") {
                  Some(String(s)) => EnumVal(s)
                  _ => return Err("invalid_enum_field")
                }
              "unknown" => Unknown
              _ => return Err("unsupported_field_type")
            }
            out.push({ key, value, })
          }
          _ => return Err("invalid_field_entry")
        }
      }
    _ => return Err("fields_must_be_array")
  }
  Ok(out)
}

///|
fn fb_parse_str_arr(j : Json) -> Result[Array[String], String] {
  let out : Array[String] = []
  match j {
    Array(items) =>
      for item in items {
        match item {
          String(s) => out.push(s)
          _ => return Err("call_ids_must_be_strings")
        }
      }
    _ => return Err("call_ids_must_be_array")
  }
  Ok(out)
}

///|
/// Parse a strict JSON payload (rejecting duplicate keys and unknown field
/// types) and run `verify_field_bindings`.
pub fn verify_field_bindings_json(
  input_json : String,
) -> Result[FieldBindingReport, String] {
  if input_json.length() > 1048576 || utf8_byte_len(input_json) > 1048576 {
    return Err("limit")
  }
  match check_no_duplicate_json_keys(input_json) {
    Ok(_) => ()
    Err(_) => return Err("duplicate_json_key")
  }
  let parsed_json = @json.parse(input_json) catch {
    _ => return Err("invalid_json")
  }
  let parsed = match parsed_json {
    Object(m) => m
    _ => return Err("root_must_be_object")
  }
  let answer_at = match parsed.get("answer_at") {
    Some(String(s)) => s
    _ => return Err("missing_answer_at")
  }
  let required_claims_total = match parsed.get("required_claims_total") {
    Some(v) =>
      match fb_parse_int64_json(v) {
        Ok(x) if x >= 0L && x <= 100000L => x.to_int()
        _ => return Err("invalid_required_claims_total")
      }
    None => 0
  }
  let has_unparsed_factual_text = match
    parsed.get("has_unparsed_factual_text") {
    Some(True) => true
    Some(False) | None => false
    Some(_) => return Err("invalid_has_unparsed_factual_text")
  }
  let citations : Array[CitationBinding] = []
  match parsed.get("citations") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Object(cm) => {
            let claim_id = match cm.get("claim_id") {
              Some(String(s)) => s
              _ => return Err("invalid_citation_claim_id")
            }
            let role = match cm.get("role") {
              Some(String(s)) => s
              _ => return Err("invalid_citation_role")
            }
            let call_ids = match cm.get("call_ids") {
              Some(cj) =>
                match fb_parse_str_arr(cj) {
                  Ok(a) => a
                  Err(e) => return Err(e)
                }
              None => return Err("missing_citation_call_ids")
            }
            citations.push({ claim_id, role, call_ids, })
          }
          _ => return Err("invalid_citation_obj")
        }
      }
    _ => return Err("missing_citations")
  }
  let assertions : Array[ClaimAssertion] = []
  match parsed.get("assertions") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Object(am) => {
            let claim_id = match am.get("claim_id") {
              Some(String(s)) => s
              _ => return Err("invalid_assertion_claim_id")
            }
            let call_ids = match am.get("call_ids") {
              Some(cj) =>
                match fb_parse_str_arr(cj) {
                  Ok(a) => a
                  Err(e) => return Err(e)
                }
              None => return Err("missing_assertion_call_ids")
            }
            let expected_fields = match am.get("expected_fields") {
              Some(fj) =>
                match fb_parse_typed_fields(fj) {
                  Ok(fs) => fs
                  Err(e) => return Err(e)
                }
              None => return Err("missing_expected_fields")
            }
            assertions.push({ claim_id, call_ids, expected_fields, })
          }
          _ => return Err("invalid_assertion_obj")
        }
      }
    _ => return Err("missing_assertions")
  }
  let evidence : Array[EvidenceRecord] = []
  match parsed.get("evidence") {
    Some(Array(arr)) =>
      for item in arr {
        match item {
          Object(em) => {
            let call_id = match em.get("call_id") {
              Some(String(s)) => s
              _ => return Err("invalid_evidence_call_id")
            }
            let status = match em.get("status") {
              Some(String(s)) => s
              _ => return Err("invalid_evidence_status")
            }
            let delivered_at = match em.get("delivered_at") {
              Some(String(s)) => s
              None => ""
              _ => return Err("invalid_evidence_delivered_at")
            }
            let fields = match em.get("fields") {
              Some(fj) =>
                match fb_parse_typed_fields(fj) {
                  Ok(fs) => fs
                  Err(e) => return Err(e)
                }
              None => return Err("missing_evidence_fields")
            }
            evidence.push({ call_id, status, delivered_at, fields, })
          }
          _ => return Err("invalid_evidence_obj")
        }
      }
    _ => return Err("missing_evidence")
  }
  Ok(
    verify_field_bindings({
      answer_at,
      required_claims_total,
      has_unparsed_factual_text,
      citations,
      assertions,
      evidence,
    }),
  )
}
