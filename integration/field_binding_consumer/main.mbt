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
      { claim_id: "in_stock", role: "supporting", call_ids: ["c_st"] },
      { claim_id: "sale_price", role: "supporting", call_ids: ["c_pr"] },
    ],
    assertions: [
      {
        claim_id: "in_stock",
        call_ids: ["c_st"],
        expected_fields: [{ key: "stock_status", value: EnumVal("in_stock") }],
      },
      {
        claim_id: "sale_price",
        call_ids: ["c_pr"],
        expected_fields: [{ key: "price_amount", value: DecimalVal(89L, 0) }],
      },
    ],
    evidence: [
      {
        call_id: "c_st",
        status: "success",
        delivered_at: "2026-12-01T00:00:02Z",
        fields: [{ key: "stock_status", value: Unknown }],
      },
      {
        call_id: "c_pr",
        status: "success",
        delivered_at: "2026-12-01T00:00:05Z",
        fields: [{ key: "price_amount", value: DecimalVal(8900L, 2) }],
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
  println("FIELD_BINDING_CONSUMER_OK")
}
