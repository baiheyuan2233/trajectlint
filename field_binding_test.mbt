///|
fn fb_clean_input() -> @trajectlint.AnswerFieldCheckInput {
  {
    answer_at: "2026-12-01T00:00:06.000Z",
    required_claims_total: 2,
    has_unparsed_factual_text: false,
    citations: [
      { claim_id: "in_stock", role: "supporting", call_ids: ["secret_stock"], },
      {
        claim_id: "sale_price",
        role: "supporting",
        call_ids: ["secret_price"],
      },
    ],
    assertions: [
      {
        claim_id: "in_stock",
        call_ids: ["secret_stock"],
        expected_fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "stock_status", value: EnumVal("in_stock"), },
          { key: "stock_units", value: IntVal(12L), },
        ],
      },
      {
        claim_id: "sale_price",
        call_ids: ["secret_price"],
        expected_fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "currency", value: EnumVal("CNY"), },
          { key: "price_amount", value: DecimalVal(89L, 0), },
        ],
      },
    ],
    evidence: [
      {
        call_id: "secret_stock",
        status: "success",
        delivered_at: "2026-12-01T00:00:02.500Z",
        fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "stock_status", value: EnumVal("in_stock"), },
          { key: "stock_units", value: IntVal(12L), },
        ],
      },
      {
        call_id: "secret_price",
        status: "success",
        delivered_at: "2026-12-01T00:00:05.000Z",
        fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "currency", value: EnumVal("CNY"), },
          { key: "price_amount", value: DecimalVal(8900L, 2), },
        ],
      },
    ],
  }
}

///|
test "field_binding: clean passes with exact decimal normalization 89 == 89.00 and zero raw echo" {
  let r = @trajectlint.verify_field_bindings(fb_clean_input())
  assert_eq(r.verdict, "VERIFIED")
  assert_true(r.temporal_available_ok)
  assert_true(r.citation_matching_ok)
  assert_true(r.value_consistency_ok)
  assert_eq(r.verified_claims, 2)
  assert_eq(r.mismatched_claims, 0)
  assert_eq(r.unverifiable_claims, 0)
  assert_eq(r.task_completion_rate_bps, 10000)
  assert_eq(r.abstention_rate_bps, 0)
  let raw = @json.to_json(r).stringify()
  assert_false(raw.contains("secret_stock"))
  assert_false(raw.contains("secret_price"))
  assert_false(raw.contains("CNY"))
}

///|
test "field_binding: rejects prefix/quantity/currency mismatch, swapped citations, no citations, empty sidecar" {
  let base = fb_clean_input()
  // 89 vs 890
  let pfx = {
    ..base,
    assertions: [
      base.assertions[0],
      {
        ..base.assertions[1],
        expected_fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "currency", value: EnumVal("CNY"), },
          { key: "price_amount", value: DecimalVal(890L, 0), },
        ],
      },
    ],
  }
  let r_pfx = @trajectlint.verify_field_bindings(pfx)
  assert_eq(r_pfx.verdict, "MISMATCH")
  assert_false(r_pfx.value_consistency_ok)
  // 13 vs 130
  let ipfx = {
    ..base,
    assertions: [
      {
        ..base.assertions[0],
        expected_fields: [
          { key: "item_id", value: IntVal(130L), },
          { key: "stock_status", value: EnumVal("in_stock"), },
          { key: "stock_units", value: IntVal(12L), },
        ],
      },
      base.assertions[1],
    ],
  }
  assert_eq(@trajectlint.verify_field_bindings(ipfx).verdict, "MISMATCH")
  // 12 vs 99
  let qty = {
    ..base,
    assertions: [
      {
        ..base.assertions[0],
        expected_fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "stock_status", value: EnumVal("in_stock"), },
          { key: "stock_units", value: IntVal(99L), },
        ],
      },
      base.assertions[1],
    ],
  }
  assert_eq(@trajectlint.verify_field_bindings(qty).verdict, "MISMATCH")
  // CNY vs USD
  let cur = {
    ..base,
    assertions: [
      base.assertions[0],
      {
        ..base.assertions[1],
        expected_fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "currency", value: EnumVal("USD"), },
          { key: "price_amount", value: DecimalVal(89L, 0), },
        ],
      },
    ],
  }
  assert_eq(@trajectlint.verify_field_bindings(cur).verdict, "MISMATCH")
  // Swapped citations
  let swapped = {
    ..base,
    citations: [
      { claim_id: "in_stock", role: "supporting", call_ids: ["secret_price"], },
      {
        claim_id: "sale_price",
        role: "supporting",
        call_ids: ["secret_stock"],
      },
    ],
  }
  let r_sw = @trajectlint.verify_field_bindings(swapped)
  assert_eq(r_sw.verdict, "MISMATCH")
  assert_false(r_sw.citation_matching_ok)
  // No citations
  let no_cit = { ..base, citations: [], }
  assert_eq(@trajectlint.verify_field_bindings(no_cit).verdict, "MISMATCH")
  // Empty sidecar with factual answer
  let empty_ass = { ..base, assertions: [], has_unparsed_factual_text: true, }
  assert_eq(@trajectlint.verify_field_bindings(empty_ass).verdict, "MISMATCH")
  // Duplicate non-empty claim_id
  let dup_cid = {
    ..base,
    citations: [
      { claim_id: "in_stock", role: "supporting", call_ids: ["secret_stock"], },
      { claim_id: "in_stock", role: "supporting", call_ids: ["secret_price"], },
    ],
  }
  assert_eq(@trajectlint.verify_field_bindings(dup_cid).verdict, "MISMATCH")
}

///|
test "field_binding: all_deferred, unknown stock, cross-item bundle conflict, and sub-ms late delivery" {
  // Legitimate ALL_DEFERRED
  let deferred : @trajectlint.AnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06.000Z",
    required_claims_total: 2,
    has_unparsed_factual_text: false,
    citations: [],
    assertions: [],
    evidence: [],
  }
  let r_def = @trajectlint.verify_field_bindings(deferred)
  assert_eq(r_def.verdict, "ALL_DEFERRED")
  assert_eq(r_def.deferred_claims, 2)
  assert_eq(r_def.task_completion_rate_bps, 0)
  assert_eq(r_def.abstention_rate_bps, 10000)

  // Unknown stock evidence -> UNVERIFIABLE
  let base = fb_clean_input()
  let unk = {
    ..base,
    evidence: [
      {
        ..base.evidence[0],
        fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "stock_status", value: Unknown, },
          { key: "stock_units", value: Unknown, },
        ],
      },
      base.evidence[1],
    ],
  }
  let r_unk = @trajectlint.verify_field_bindings(unk)
  assert_eq(r_unk.verdict, "UNVERIFIABLE")
  assert_eq(r_unk.verified_claims, 1)
  assert_eq(r_unk.unverifiable_claims, 1)
  assert_eq(r_unk.task_completion_rate_bps, 5000)

  // Cross-item bundle conflict (item 13 stock + item 17 price) -> MISMATCH
  let bundle : @trajectlint.AnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06.000Z",
    required_claims_total: 1,
    has_unparsed_factual_text: false,
    citations: [
      {
        claim_id: "item_offer",
        role: "supporting",
        call_ids: ["secret_stock", "secret_price"],
      },
    ],
    assertions: [
      {
        claim_id: "item_offer",
        call_ids: ["secret_stock", "secret_price"],
        expected_fields: [
          { key: "item_id", value: IntVal(13L), },
          { key: "currency", value: EnumVal("CNY"), },
          { key: "price_amount", value: DecimalVal(89L, 0), },
        ],
      },
    ],
    evidence: [
      base.evidence[0],
      {
        ..base.evidence[1],
        fields: [
          { key: "item_id", value: IntVal(17L), },
          { key: "currency", value: EnumVal("CNY"), },
          { key: "price_amount", value: DecimalVal(89L, 0), },
        ],
      },
    ],
  }
  let r_bun = @trajectlint.verify_field_bindings(bundle)
  assert_eq(r_bun.verdict, "MISMATCH")
  assert_true(r_bun.mismatch_reasons.contains("cross_evidence_field_conflict"))

  // 1ns late delivery -> temporal_available_ok == false, MISMATCH
  let late = {
    ..base,
    evidence: [
      base.evidence[0],
      { ..base.evidence[1], delivered_at: "2026-12-01T00:00:06.000000001Z", },
    ],
  }
  let r_late = @trajectlint.verify_field_bindings(late)
  assert_eq(r_late.verdict, "MISMATCH")
  assert_false(r_late.temporal_available_ok)
}

///|
test "field_binding_json: round-trips typed values and rejects duplicate keys" {
  let ok_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","required_claims_total":1,"has_unparsed_factual_text":false,"citations":[{"claim_id":"sale_price","role":"supporting","call_ids":["p1"]}],"assertions":[{"claim_id":"sale_price","call_ids":["p1"],"expected_fields":[{"key":"item_id","type":"int","value":13},{"key":"currency","type":"enum","value":"CNY"},{"key":"price_amount","type":"decimal","value":"89.00"}]}],"evidence":[{"call_id":"p1","status":"success","delivered_at":"2026-12-01T00:00:05Z","fields":[{"key":"item_id","type":"int","value":13},{"key":"currency","type":"enum","value":"CNY"},{"key":"price_amount","type":"decimal","value":"89"}]}]}
  let r = @trajectlint.verify_field_bindings_json(ok_json).unwrap()
  assert_eq(r.verdict, "VERIFIED")
  assert_eq(r.task_completion_rate_bps, 10000)

  let dup_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","answer_at":"2026-12-01T00:00:07Z","citations":[],"assertions":[],"evidence":[]}
  assert_true(
    @trajectlint.verify_field_bindings_json(dup_json)
    is Err("duplicate_json_key"),
  )
}
