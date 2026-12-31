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
///   Reports emit ONLY anonymous 1-based input coordinates, counts, booleans,
///   verdict strings, and fixed reason codes — NEVER raw call IDs, claim IDs,
///   timestamps, or field values.
///
/// Denominator & abstention contract:
///   - `deferred_claims` and `abstention_rate_bps` count ONLY explicitly
///     unanswered required claims. Answered-but-wrong, late, duplicate, or
///     unverifiable claims NEVER inflate `deferred_claims` or
///     `abstention_rate_bps`.
///   - `verify_field_bindings` (`denominator_mode = "count_only_inferred"`)
///     receives only `required_claims_total` without claim identities; it
///     infers unanswered count as `max(0, total - answered)` (unless
///     `has_unparsed_factual_text`) and caps verified completion so extra
///     unrelated claims cannot mask failed/unverifiable required claims.
///   - `verify_field_bindings_strict` (`denominator_mode = "explicit_required_ids"`)
///     accepts explicit `required_claim_ids` and computes completion and
///     abstention strictly over those required identities.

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
#derive(Eq, Debug)
pub(all) struct StrictAnswerFieldCheckInput {
  answer_at : String
  required_claim_ids : Array[String]
  has_unparsed_factual_text : Bool
  citations : Array[CitationBinding]
  assertions : Array[ClaimAssertion]
  evidence : Array[EvidenceRecord]
}

///|
#derive(Eq, Debug)
pub struct ClaimFieldCheckResult {
  claim_pos : Int32
  assertion_pos : Int32?
  citation_pos : Int32?
  assertion_positions : Array[Int32]
  citation_positions : Array[Int32]
  temporal_available : Bool
  citation_matched : Bool
  value_consistent : Bool
  unverifiable_reasons : Array[String]
  mismatch_reasons : Array[String]
}

///|
pub impl ToJson for ClaimFieldCheckResult with fn to_json(self) -> Json {
  let obj : Map[String, Json] = Map([])
  obj.set("claim_pos", Json::number(self.claim_pos.to_double()))
  obj.set(
    "assertion_pos",
    match self.assertion_pos {
      Some(p) => Json::number(p.to_double())
      None => Json::null()
    },
  )
  obj.set(
    "citation_pos",
    match self.citation_pos {
      Some(p) => Json::number(p.to_double())
      None => Json::null()
    },
  )
  obj.set(
    "assertion_positions",
    Json::array(
      self.assertion_positions.map(fn(p) { Json::number(p.to_double()) }),
    ),
  )
  obj.set(
    "citation_positions",
    Json::array(
      self.citation_positions.map(fn(p) { Json::number(p.to_double()) }),
    ),
  )
  obj.set("temporal_available", Json::boolean(self.temporal_available))
  obj.set("citation_matched", Json::boolean(self.citation_matched))
  obj.set("value_consistent", Json::boolean(self.value_consistent))
  obj.set(
    "unverifiable_reasons",
    Json::array(self.unverifiable_reasons.map(fn(s) { Json::string(s) })),
  )
  obj.set(
    "mismatch_reasons",
    Json::array(self.mismatch_reasons.map(fn(s) { Json::string(s) })),
  )
  Json::object(obj)
}

///|
#derive(ToJson, Eq, Debug)
pub struct FieldBindingReport {
  verdict : String
  temporal_available_ok : Bool
  citation_matching_ok : Bool
  value_consistency_ok : Bool
  required_claims_total : Int32
  denominator_mode : String
  answered_claims : Int32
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
/// Normalize a fixed-point decimal `(mantissa, scale)` with non-negative scale
/// by stripping trailing decimal zeros so `DecimalVal(89L, 0)` equals
/// `DecimalVal(8900L, 2)` and `DecimalVal(0L, 3)` equals `DecimalVal(0L, 0)`.
fn fb_normalize_decimal(mantissa : Int64, scale : Int32) -> (Int64, Int32) {
  if mantissa == 0L {
    return (0L, 0)
  }
  let mut m = mantissa
  let mut s = scale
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
      if s1 < 0 || s2 < 0 {
        false
      } else {
        fb_normalize_decimal(m1, s1) == fb_normalize_decimal(m2, s2)
      }
    (BoolVal(x), BoolVal(y)) => x == y
    (EnumVal(x), EnumVal(y)) => x == y
    _ => false
  }
}

///|
fn fb_lex_cmp(a : String, b : String) -> Int32 {
  let la = a.length()
  let lb = b.length()
  let n = if la < lb { la } else { lb }
  for i = 0; i < n; i = i + 1 {
    let ca = a[i].to_int()
    let cb = b[i].to_int()
    if ca != cb {
      return if ca < cb { -1 } else { 1 }
    }
  }
  if la < lb {
    -1
  } else if la > lb {
    1
  } else {
    0
  }
}

///|
fn fb_sort_strings(arr : Array[String]) -> Unit {
  arr.sort_by(fb_lex_cmp)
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
  fb_sort_strings(out)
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
fn fb_validate_required_ids(ids : Array[String]) -> Bool {
  let seen : Map[String, Bool] = Map([])
  for id in ids {
    if id == "" || seen.contains(id) {
      return false
    }
    seen.set(id, true)
  }
  true
}

///|
fn fb_rate_bps(numerator : Int32, denominator : Int32) -> Int32 {
  if denominator <= 0 || numerator <= 0 {
    return 0
  }
  let clamped = if numerator > denominator { denominator } else { numerator }
  (clamped.to_int64() * 10000L / denominator.to_int64()).to_int()
}

///|
fn fb_verify_impl(
  answer_at : String,
  req_total_raw : Int32,
  req_ids_opt : Array[String]?,
  has_unparsed_factual_text : Bool,
  citations : Array[CitationBinding],
  assertions : Array[ClaimAssertion],
  evidence : Array[EvidenceRecord],
) -> FieldBindingReport {
  let scope_notice = "structured_field_binding_only_not_general_fact_checking"
  let mut temporal_ok = true
  let mut citation_ok = true
  let mut value_ok = true
  let unv_global : Array[String] = []
  let mis_global : Array[String] = []
  let claim_results : Array[ClaimFieldCheckResult] = []

  // Validate denominator contract
  let mut denom_valid = true
  let mut req_total = 0
  let mut denominator_mode = "zero_or_invalid"
  let req_id_set : Map[String, Bool] = Map([])
  match req_ids_opt {
    Some(ids) =>
      if !fb_validate_required_ids(ids) {
        denom_valid = false
        citation_ok = false
        fb_push_unique(mis_global, "invalid_required_claim_ids")
      } else {
        req_total = ids.length()
        if req_total > 0 {
          denominator_mode = "explicit_required_ids"
          for id in ids {
            req_id_set.set(id, true)
          }
        }
      }
    None =>
      if req_total_raw < 0 {
        denom_valid = false
        value_ok = false
        fb_push_unique(mis_global, "negative_required_claims_total")
      } else {
        req_total = req_total_raw
        if req_total > 0 {
          denominator_mode = "count_only_inferred"
        }
      }
  }

  let ans_inst : AuditInstant? = match parse_audit_instant(answer_at) {
    Ok(t) => Some(t)
    Err(_) => {
      temporal_ok = false
      fb_push_unique(unv_global, "missing_or_invalid_answer_timestamp")
      None
    }
  }

  if has_unparsed_factual_text {
    value_ok = false
    fb_push_unique(mis_global, "unparsed_factual_text")
  }

  // Index evidence by call_id (detecting empty call_id, duplicate call_id, and
  // per-record field validation defects matching JSON strictness).
  let ev_map : Map[String, EvidenceRecord] = Map([])
  let dup_ev_ids : Map[String, Bool] = Map([])
  let ev_bad_key : Map[String, Bool] = Map([])
  let ev_neg_scale : Map[String, Bool] = Map([])
  for ev in evidence {
    if ev.call_id == "" {
      temporal_ok = false
      fb_push_unique(mis_global, "empty_evidence_call_id")
      continue
    }
    let mut rec_has_empty_key = false
    let mut rec_has_neg_scale = false
    for f in ev.fields {
      if f.key == "" {
        rec_has_empty_key = true
        value_ok = false
        fb_push_unique(mis_global, "empty_field_key")
      }
      if f.value is DecimalVal(_, s) && s < 0 {
        rec_has_neg_scale = true
        value_ok = false
        fb_push_unique(mis_global, "negative_decimal_scale")
      }
    }
    if ev_map.contains(ev.call_id) {
      dup_ev_ids.set(ev.call_id, true)
    } else {
      ev_map.set(ev.call_id, ev)
    }
    if rec_has_empty_key {
      ev_bad_key.set(ev.call_id, true)
    }
    if rec_has_neg_scale {
      ev_neg_scale.set(ev.call_id, true)
    }
  }

  // Index ALL assertions in input order (never discard duplicates)
  let all_keys : Array[String] = []
  let key_seen : Map[String, Bool] = Map([])
  let ass_by_key : Map[String, Array[ClaimAssertion]] = Map([])
  let ass_pos_by_key : Map[String, Array[Int32]] = Map([])
  let mut empty_claim_entries = 0

  for idx = 0; idx < assertions.length(); idx = idx + 1 {
    let a = assertions[idx]
    if a.claim_id == "" {
      citation_ok = false
      empty_claim_entries = empty_claim_entries + 1
      fb_push_unique(mis_global, "empty_assertion_claim_id")
      for ef in a.expected_fields {
        if ef.key == "" {
          value_ok = false
          fb_push_unique(mis_global, "empty_field_key")
        }
        if ef.value is DecimalVal(_, s) && s < 0 {
          value_ok = false
          fb_push_unique(mis_global, "negative_decimal_scale")
        }
      }
      continue
    }
    if !key_seen.contains(a.claim_id) {
      key_seen.set(a.claim_id, true)
      all_keys.push(a.claim_id)
    }
    match ass_by_key.get(a.claim_id) {
      Some(arr) => arr.push(a)
      None => ass_by_key.set(a.claim_id, [a])
    }
    match ass_pos_by_key.get(a.claim_id) {
      Some(arr) => arr.push(idx + 1)
      None => ass_pos_by_key.set(a.claim_id, [idx + 1])
    }
  }

  // Index ALL citations in input order (never discard duplicates)
  let cit_by_key : Map[String, Array[CitationBinding]] = Map([])
  let cit_pos_by_key : Map[String, Array[Int32]] = Map([])

  for idx = 0; idx < citations.length(); idx = idx + 1 {
    let c = citations[idx]
    if c.claim_id == "" {
      citation_ok = false
      empty_claim_entries = empty_claim_entries + 1
      fb_push_unique(mis_global, "empty_citation_claim_id")
      continue
    }
    if !key_seen.contains(c.claim_id) {
      key_seen.set(c.claim_id, true)
      all_keys.push(c.claim_id)
    }
    match cit_by_key.get(c.claim_id) {
      Some(arr) => arr.push(c)
      None => cit_by_key.set(c.claim_id, [c])
    }
    match cit_pos_by_key.get(c.claim_id) {
      Some(arr) => arr.push(idx + 1)
      None => cit_pos_by_key.set(c.claim_id, [idx + 1])
    }
  }

  // Legitimate ALL_DEFERRED only when no citations, no assertions, no unparsed
  // text, valid denominator, and no global evidence validation defects.
  if citations.is_empty() &&
    assertions.is_empty() &&
    !has_unparsed_factual_text &&
    denom_valid &&
    mis_global.is_empty() {
    let deferred = req_total
    let abs_bps = if req_total > 0 { 10000 } else { 0 }
    let verdict = if temporal_ok { "ALL_DEFERRED" } else { "UNVERIFIABLE" }
    fb_sort_strings(unv_global)
    return {
      verdict,
      temporal_available_ok: temporal_ok,
      citation_matching_ok: true,
      value_consistency_ok: true,
      required_claims_total: req_total,
      denominator_mode,
      answered_claims: 0,
      verified_claims: 0,
      mismatched_claims: 0,
      unverifiable_claims: 0,
      deferred_claims: deferred,
      task_completion_rate_bps: 0,
      abstention_rate_bps: abs_bps,
      unverifiable_reasons: unv_global,
      mismatch_reasons: [],
      claim_results: [],
      scope_notice,
    }
  }

  if assertions.is_empty() &&
    (!citations.is_empty() || has_unparsed_factual_text) {
    citation_ok = false
    value_ok = false
    fb_push_unique(mis_global, "empty_assertions_with_nonempty_answer")
  }
  if citations.is_empty() &&
    (!assertions.is_empty() || has_unparsed_factual_text) {
    citation_ok = false
    fb_push_unique(mis_global, "missing_actual_citations")
  }

  let mut verified = 0
  let mut req_verified = 0
  let mut req_answered = 0
  let mut mismatched = 0
  let mut unverifiable = 0

  for i = 0; i < all_keys.length(); i = i + 1 {
    let key = all_keys[i]
    let cits = match cit_by_key.get(key) {
      Some(arr) => arr
      None => []
    }
    let asses = match ass_by_key.get(key) {
      Some(arr) => arr
      None => []
    }
    let ass_positions = match ass_pos_by_key.get(key) {
      Some(arr) => arr
      None => []
    }
    let cit_positions = match cit_pos_by_key.get(key) {
      Some(arr) => arr
      None => []
    }
    let assertion_pos : Int32? = if ass_positions.is_empty() {
      None
    } else {
      Some(ass_positions[0])
    }
    let citation_pos : Int32? = if cit_positions.is_empty() {
      None
    } else {
      Some(cit_positions[0])
    }
    let claim_pos : Int32 = match assertion_pos {
      Some(p) => p
      None =>
        match citation_pos {
          Some(p) => p
          None => i + 1
        }
    }

    let mut c_temp_ok = ans_inst is Some(_)
    let mut c_cit_ok = true
    let mut c_val_ok = true
    let c_unv : Array[String] = []
    let c_mis : Array[String] = []

    if cits.is_empty() {
      c_cit_ok = false
      fb_push_unique(c_mis, "missing_citation_entry")
    }
    if asses.is_empty() {
      c_cit_ok = false
      fb_push_unique(c_mis, "missing_assertion_entry")
    }
    if cits.length() > 1 {
      c_cit_ok = false
      fb_push_unique(c_mis, "duplicate_citation_claim_id")
    }
    if asses.length() > 1 {
      c_cit_ok = false
      c_val_ok = false
      fb_push_unique(c_mis, "duplicate_assertion_claim_id")
    }

    // Gather evidence fields across ALL citations for this claim (order-invariant)
    let merged_ev_fields : Map[String, TypedFieldValue] = Map([])
    let conflicting_ev_keys : Map[String, Bool] = Map([])
    let dup_ev_field_keys : Map[String, Bool] = Map([])
    let all_cit_call_ids : Array[String] = []

    for cit in cits {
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
      for cid in cit_sorted {
        if !all_cit_call_ids.contains(cid) {
          all_cit_call_ids.push(cid)
        }
      }
      for ass in asses {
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
    }
    fb_sort_strings(all_cit_call_ids)

    for cid in all_cit_call_ids {
      if cid == "" {
        c_cit_ok = false
        fb_push_unique(c_mis, "empty_evidence_call_id")
        continue
      }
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
          if ev_bad_key.contains(cid) {
            c_val_ok = false
            fb_push_unique(c_mis, "empty_field_key")
          }
          if ev_neg_scale.contains(cid) {
            c_val_ok = false
            fb_push_unique(c_mis, "negative_decimal_scale")
          }
          // Detect duplicate keys inside a single evidence record
          let seen_in_rec : Map[String, Bool] = Map([])
          for f in ev.fields {
            if f.key == "" {
              continue
            }
            if f.value is DecimalVal(_, s) && s < 0 {
              conflicting_ev_keys.set(f.key, true)
              continue
            }
            if seen_in_rec.contains(f.key) {
              c_val_ok = false
              dup_ev_field_keys.set(f.key, true)
              conflicting_ev_keys.set(f.key, true)
              fb_push_unique(c_mis, "duplicate_evidence_field_key")
              continue
            }
            seen_in_rec.set(f.key, true)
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

    // Evaluate ALL assertions for this claim (order-invariant union of defects)
    for ass in asses {
      if ass.expected_fields.is_empty() {
        c_val_ok = false
        fb_push_unique(c_unv, "empty_expected_fields")
      }
      let seen_exp : Map[String, Bool] = Map([])
      for ef in ass.expected_fields {
        if ef.key == "" {
          c_val_ok = false
          fb_push_unique(c_mis, "empty_field_key")
          continue
        }
        if ef.value is DecimalVal(_, s) && s < 0 {
          c_val_ok = false
          fb_push_unique(c_mis, "negative_decimal_scale")
          continue
        }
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
        if dup_ev_field_keys.contains(ef.key) {
          c_val_ok = false
          fb_push_unique(c_mis, "duplicate_evidence_field_key")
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
            fb_push_unique(c_mis, "missing_evidence_field")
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

    fb_sort_strings(c_unv)
    fb_sort_strings(c_mis)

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

    let is_req = req_id_set.contains(key)
    if is_req {
      req_answered = req_answered + 1
    }

    let is_claim_verified = c_temp_ok &&
      c_cit_ok &&
      c_val_ok &&
      c_unv.is_empty() &&
      c_mis.is_empty()
    if is_claim_verified {
      verified = verified + 1
      if is_req {
        req_verified = req_verified + 1
      }
    } else if !c_mis.is_empty() {
      mismatched = mismatched + 1
    } else {
      unverifiable = unverifiable + 1
    }

    claim_results.push({
      claim_pos,
      assertion_pos,
      citation_pos,
      assertion_positions: ass_positions,
      citation_positions: cit_positions,
      temporal_available: c_temp_ok,
      citation_matched: c_cit_ok,
      value_consistent: c_val_ok,
      unverifiable_reasons: c_unv,
      mismatch_reasons: c_mis,
    })
  }

  let answered_claims = all_keys.length()
  let mut deferred = 0
  let mut completion_bps = 0
  let mut abstention_bps = 0

  if denom_valid && req_total > 0 {
    match req_ids_opt {
      Some(_) => {
        deferred = if has_unparsed_factual_text {
          0
        } else {
          req_total - req_answered
        }
        let eff_verified = if req_verified > empty_claim_entries {
          req_verified - empty_claim_entries
        } else {
          0
        }
        completion_bps = fb_rate_bps(eff_verified, req_total)
        abstention_bps = fb_rate_bps(deferred, req_total)
      }
      None => {
        deferred = if has_unparsed_factual_text || answered_claims >= req_total {
          0
        } else {
          req_total - answered_claims
        }
        // Conservative non-padded cap: extra verified claims cannot mask
        // mismatched, unverifiable, or empty-id entries within req_total.
        let non_verified_penalty = mismatched +
          unverifiable +
          empty_claim_entries
        let max_req_verified = if req_total > non_verified_penalty {
          req_total - non_verified_penalty
        } else {
          0
        }
        let eff_verified = if verified < max_req_verified {
          verified
        } else {
          max_req_verified
        }
        completion_bps = fb_rate_bps(eff_verified, req_total)
        abstention_bps = fb_rate_bps(deferred, req_total)
      }
    }
  }

  fb_sort_strings(unv_global)
  fb_sort_strings(mis_global)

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
    denominator_mode,
    answered_claims,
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
/// Verify structured claim-evidence bindings for a single assistant answer
/// using `required_claims_total` (count-only denominator mode).
pub fn verify_field_bindings(
  input : AnswerFieldCheckInput,
) -> FieldBindingReport {
  fb_verify_impl(
    input.answer_at,
    input.required_claims_total,
    None,
    input.has_unparsed_factual_text,
    input.citations,
    input.assertions,
    input.evidence,
  )
}

///|
/// Verify structured claim-evidence bindings with explicit `required_claim_ids`
/// so completion and abstention rates track exact required identities.
pub fn verify_field_bindings_strict(
  input : StrictAnswerFieldCheckInput,
) -> FieldBindingReport {
  fb_verify_impl(
    input.answer_at,
    input.required_claim_ids.length(),
    Some(input.required_claim_ids),
    input.has_unparsed_factual_text,
    input.citations,
    input.assertions,
    input.evidence,
  )
}

///|
/// Exact signed Int64 string parser covering `[-9223372036854775808,
/// 9223372036854775807]` without floating-point conversion.
fn fb_parse_int64_str(raw : String) -> Result[Int64, String] {
  let chars = raw.to_array()
  if chars.is_empty() {
    return Err("empty_int")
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
    return Err("invalid_int")
  }
  let int64_min : Int64 = -9223372036854775807L - 1L
  let int64_max : Int64 = 9223372036854775807L
  let mut acc = 0L
  while idx < chars.length() {
    let ch = chars[idx]
    if ch < '0' || ch > '9' {
      return Err("invalid_int")
    }
    let d = (ch.to_int() - '0'.to_int()).to_int64()
    if neg {
      if acc < (int64_min + d) / 10L {
        return Err("int_overflow")
      }
      acc = acc * 10L - d
    } else {
      if acc > (int64_max - d) / 10L {
        return Err("int_overflow")
      }
      acc = acc * 10L + d
    }
    idx = idx + 1
  }
  Ok(acc)
}

///|
/// Exact signed fixed-point decimal string parser covering the full signed
/// Int64 mantissa range without floating-point conversion. Trailing zeros after
/// `.` are stripped before accumulation so `-9223372036854775808.00` succeeds.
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
  // Validate syntax and locate decimal point
  let mut dot_pos = -1
  let mut digits = 0
  for k = idx; k < chars.length(); k = k + 1 {
    let ch = chars[k]
    if ch == '.' {
      if dot_pos >= 0 {
        return Err("invalid_decimal")
      }
      dot_pos = k
    } else if ch >= '0' && ch <= '9' {
      digits = digits + 1
    } else {
      return Err("invalid_decimal")
    }
  }
  if digits == 0 {
    return Err("invalid_decimal")
  }
  // Trim trailing fractional zeros before accumulating mantissa
  let mut end_idx = chars.length()
  if dot_pos >= 0 {
    while end_idx > dot_pos + 1 && chars[end_idx - 1] == '0' {
      end_idx = end_idx - 1
    }
  }
  let int64_min : Int64 = -9223372036854775807L - 1L
  let int64_max : Int64 = 9223372036854775807L
  let mut acc = 0L
  let mut scale = 0
  let mut in_frac = false
  while idx < end_idx {
    let ch = chars[idx]
    if ch == '.' {
      in_frac = true
    } else {
      let d = (ch.to_int() - '0'.to_int()).to_int64()
      if neg {
        if acc < (int64_min + d) / 10L {
          return Err("decimal_overflow")
        }
        acc = acc * 10L - d
      } else {
        if acc > (int64_max - d) / 10L {
          return Err("decimal_overflow")
        }
        acc = acc * 10L + d
      }
      if in_frac {
        scale = scale + 1
      }
    }
    idx = idx + 1
  }
  let (nm, ns) = fb_normalize_decimal(acc, scale)
  Ok(DecimalVal(nm, ns))
}

///|
fn fb_parse_int64_json(j : Json) -> Result[Int64, String] {
  match j {
    Number(n, repr~) =>
      match repr {
        Some(raw) => fb_parse_int64_str(raw)
        None =>
          if n >= -9007199254740991.0 && n <= 9007199254740991.0 {
            let i = n.to_int64()
            if i.to_double() == n {
              Ok(i)
            } else {
              Err("invalid_int")
            }
          } else {
            Err("invalid_int")
          }
      }
    String(s) => fb_parse_int64_str(s)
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
/// Parse a strict JSON payload (rejecting duplicate keys, invalid Int64 bounds,
/// empty field keys, and unknown field types) and run `verify_field_bindings`
/// (or `verify_field_bindings_strict` when `required_claim_ids` is present).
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
  let req_ids_opt : Array[String]? = match parsed.get("required_claim_ids") {
    Some(rj) =>
      match fb_parse_str_arr(rj) {
        Ok(ids) =>
          if !fb_validate_required_ids(ids) {
            return Err("invalid_required_claim_ids")
          } else {
            Some(ids)
          }
        Err(_) => return Err("invalid_required_claim_ids")
      }
    None => None
  }
  let has_req_total = parsed.contains("required_claims_total")
  let required_claims_total = match parsed.get("required_claims_total") {
    Some(v) =>
      match fb_parse_int64_json(v) {
        Ok(x) if x >= 0L && x <= 100000L => x.to_int()
        _ => return Err("invalid_required_claims_total")
      }
    None => 0
  }
  match req_ids_opt {
    Some(ids) =>
      if has_req_total && required_claims_total != ids.length() {
        return Err("required_claims_total_mismatch")
      }
    None => ()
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
  match req_ids_opt {
    Some(ids) =>
      Ok(
        verify_field_bindings_strict({
          answer_at,
          required_claim_ids: ids,
          has_unparsed_factual_text,
          citations,
          assertions,
          evidence,
        }),
      )
    None =>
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
}
