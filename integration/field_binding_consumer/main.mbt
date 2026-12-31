///|
/// Out-of-repo consumer contract test for `baiheyuan2233/trajectlint`'s
/// optional pure MoonBit structured field-binding API.
/// Runs identically on both `--target js` and `--target wasm-gc`.
fn main {
  let clean_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","required_claims_total":2,"has_unparsed_factual_text":false,"citations":[{"claim_id":"in_stock","role":"supporting","call_ids":["c_st"]},{"claim_id":"sale_price","role":"supporting","call_ids":["c_pr"]}],"assertions":[{"claim_id":"in_stock","call_ids":["c_st"],"expected_fields":[{"key":"item_id","type":"int","value":13},{"key":"stock_status","type":"enum","value":"in_stock"},{"key":"stock_units","type":"int","value":12}]},{"claim_id":"sale_price","call_ids":["c_pr"],"expected_fields":[{"key":"item_id","type":"int","value":13},{"key":"currency","type":"enum","value":"CNY"},{"key":"price_amount","type":"decimal","value":"89.00"}]}],"evidence":[{"call_id":"c_st","status":"success","delivered_at":"2026-12-01T00:00:02Z","fields":[{"key":"item_id","type":"int","value":13},{"key":"stock_status","type":"enum","value":"in_stock"},{"key":"stock_units","type":"int","value":12}]},{"call_id":"c_pr","status":"success","delivered_at":"2026-12-01T00:00:05Z","fields":[{"key":"item_id","type":"int","value":13},{"key":"currency","type":"enum","value":"CNY"},{"key":"price_amount","type":"decimal","value":"89"}]}]}
  let r_clean = @tl.verify_field_bindings_json(clean_json).unwrap()
  if r_clean.verdict != "VERIFIED" || r_clean.task_completion_rate_bps != 10000 {
    abort("clean case failed")
  }
  // Tampered price prefix 89 -> 890
  let pfx_json = clean_json.replace(old="\"89.00\"", new="\"890\"")
  let r_pfx = @tl.verify_field_bindings_json(pfx_json).unwrap()
  if r_pfx.verdict != "MISMATCH" || r_pfx.value_consistency_ok {
    abort("prefix case failed")
  }
  // Unknown stock -> UNVERIFIABLE (1/2)
  let unk_ev : @tl.AnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06Z",
    required_claims_total: 2,
    has_unparsed_factual_text: false,
    citations: [
      { claim_id: "in_stock", role: "supporting", call_ids: ["c_st"], },
      { claim_id: "sale_price", role: "supporting", call_ids: ["c_pr"], },
    ],
    assertions: [
      {
        claim_id: "in_stock",
        call_ids: ["c_st"],
        expected_fields: [{ key: "stock_status", value: EnumVal("in_stock"), }],
      },
      {
        claim_id: "sale_price",
        call_ids: ["c_pr"],
        expected_fields: [{ key: "price_amount", value: DecimalVal(89L, 0), }],
      },
    ],
    evidence: [
      {
        call_id: "c_st",
        status: "success",
        delivered_at: "2026-12-01T00:00:02Z",
        fields: [{ key: "stock_status", value: Unknown, }],
      },
      {
        call_id: "c_pr",
        status: "success",
        delivered_at: "2026-12-01T00:00:05Z",
        fields: [{ key: "price_amount", value: DecimalVal(8900L, 2), }],
      },
    ],
  }
  let r_unk = @tl.verify_field_bindings(unk_ev)
  if r_unk.verdict != "UNVERIFIABLE" || r_unk.task_completion_rate_bps != 5000 {
    abort("unknown stock case failed")
  }
  // Legitimate ALL_DEFERRED
  let def_in : @tl.AnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06Z",
    required_claims_total: 2,
    has_unparsed_factual_text: false,
    citations: [],
    assertions: [],
    evidence: [],
  }
  let r_def = @tl.verify_field_bindings(def_in)
  if r_def.verdict != "ALL_DEFERRED" || r_def.deferred_claims != 2 {
    abort("all_deferred case failed")
  }
  // Empty sidecar bypass rejected
  let emp_in : @tl.AnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06Z",
    required_claims_total: 2,
    has_unparsed_factual_text: true,
    citations: [],
    assertions: [],
    evidence: [],
  }
  let r_emp = @tl.verify_field_bindings(emp_in)
  if r_emp.verdict != "MISMATCH" {
    abort("empty sidecar bypass failed")
  }
  // Strict explicit required_claim_ids: wrong answer MUST NOT count as abstention,
  // and first input assertion MUST report assertion_pos == Some(1) even if z_* > a_*.
  let strict_in : @tl.StrictAnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06Z",
    required_claim_ids: ["z_first", "a_second"],
    has_unparsed_factual_text: false,
    citations: [
      { claim_id: "z_first", role: "supporting", call_ids: ["c1"], },
      { claim_id: "a_second", role: "supporting", call_ids: ["c2"], },
    ],
    assertions: [
      {
        claim_id: "z_first",
        call_ids: ["c1"],
        expected_fields: [{ key: "units", value: IntVal(99L), }],
      },
      {
        claim_id: "a_second",
        call_ids: ["c2"],
        expected_fields: [{ key: "units", value: IntVal(12L), }],
      },
    ],
    evidence: [
      {
        call_id: "c1",
        status: "success",
        delivered_at: "2026-12-01T00:00:06Z",
        fields: [{ key: "units", value: IntVal(12L), }],
      },
      {
        call_id: "c2",
        status: "success",
        delivered_at: "2026-12-01T00:00:06Z",
        fields: [{ key: "units", value: IntVal(12L), }],
      },
    ],
  }
  let r_st = @tl.verify_field_bindings_strict(strict_in)
  if r_st.verdict != "MISMATCH" ||
    r_st.denominator_mode != "explicit_required_ids" ||
    r_st.deferred_claims != 0 ||
    r_st.abstention_rate_bps != 0 ||
    r_st.task_completion_rate_bps != 5000 ||
    r_st.claim_results[0].claim_pos != 1 ||
    r_st.claim_results[0].assertion_pos != Some(1) {
    abort("strict required_claim_ids check failed")
  }
  // Full signed Int64 lower bound (-9223372036854775808)
  let min_i64_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","required_claims_total":1,"has_unparsed_factual_text":false,"citations":[{"claim_id":"c","role":"supporting","call_ids":["e"]}],"assertions":[{"claim_id":"c","call_ids":["e"],"expected_fields":[{"key":"v","type":"int","value":"-9223372036854775808"}]}],"evidence":[{"call_id":"e","status":"success","delivered_at":"2026-12-01T00:00:06Z","fields":[{"key":"v","type":"int","value":"-9223372036854775808"}]}]}
  let r_min = @tl.verify_field_bindings_json(min_i64_json).unwrap()
  if r_min.verdict != "VERIFIED" {
    abort("Int64 min bound failed")
  }
  println("FIELD_BINDING_CONSUMER_OK")
}
