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
  assert_eq(r.denominator_mode, "count_only_inferred")
  assert_eq(r.answered_claims, 2)
  assert_eq(r.verified_claims, 2)
  assert_eq(r.mismatched_claims, 0)
  assert_eq(r.unverifiable_claims, 0)
  assert_eq(r.deferred_claims, 0)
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
  assert_eq(r_pfx.deferred_claims, 0)
  assert_eq(r_pfx.abstention_rate_bps, 0)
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
  assert_eq(r_sw.abstention_rate_bps, 0)
  // No citations
  let no_cit = { ..base, citations: [], }
  let r_nc = @trajectlint.verify_field_bindings(no_cit)
  assert_eq(r_nc.verdict, "MISMATCH")
  assert_true(r_nc.claim_results[0].citation_pos is None)
  assert_eq(r_nc.claim_results[0].assertion_pos, Some(1))
  // Empty sidecar with factual answer
  let empty_ass = { ..base, assertions: [], has_unparsed_factual_text: true, }
  let r_ea = @trajectlint.verify_field_bindings(empty_ass)
  assert_eq(r_ea.verdict, "MISMATCH")
  assert_eq(r_ea.deferred_claims, 0)
  assert_eq(r_ea.abstention_rate_bps, 0)
  assert_true(r_ea.claim_results[0].assertion_pos is None)
  assert_eq(r_ea.claim_results[0].citation_pos, Some(1))
  // Duplicate non-empty claim_id disqualifies that claim from verified
  let dup_cid = {
    ..base,
    citations: [
      { claim_id: "in_stock", role: "supporting", call_ids: ["secret_stock"], },
      { claim_id: "in_stock", role: "supporting", call_ids: ["secret_price"], },
      {
        claim_id: "sale_price",
        role: "supporting",
        call_ids: ["secret_price"],
      },
    ],
  }
  let r_dup = @trajectlint.verify_field_bindings(dup_cid)
  assert_eq(r_dup.verdict, "MISMATCH")
  assert_eq(r_dup.verified_claims, 1)
  assert_eq(r_dup.mismatched_claims, 1)
  assert_true(
    r_dup.claim_results[0].mismatch_reasons.contains(
      "duplicate_citation_claim_id",
    ),
  )
}

///|
test "field_binding: input coordinates, renaming invariance, duplicate conflict order invariance" {
  // z_first before a_other: first input assertion MUST be claim_pos=1, assertion_pos=Some(1)
  let mk = fn(
    id1 : String,
    id2 : String,
    dup_order : Int32,
  ) -> @trajectlint.AnswerFieldCheckInput {
    let a_good : @trajectlint.ClaimAssertion = {
      claim_id: id1,
      call_ids: ["c1"],
      expected_fields: [{ key: "units", value: IntVal(12L), }],
    }
    let a_bad : @trajectlint.ClaimAssertion = {
      claim_id: id1,
      call_ids: ["c1"],
      expected_fields: [{ key: "units", value: IntVal(99L), }],
    }
    let assertions : Array[@trajectlint.ClaimAssertion] = if dup_order == 0 {
      [
        a_bad,
        {
          claim_id: id2,
          call_ids: ["c2"],
          expected_fields: [{ key: "units", value: IntVal(12L), }],
        },
      ]
    } else if dup_order == 1 {
      [
        a_good,
        a_bad,
        {
          claim_id: id2,
          call_ids: ["c2"],
          expected_fields: [{ key: "units", value: IntVal(12L), }],
        },
      ]
    } else if dup_order == 2 {
      [
        a_bad,
        a_good,
        {
          claim_id: id2,
          call_ids: ["c2"],
          expected_fields: [{ key: "units", value: IntVal(12L), }],
        },
      ]
    } else {
      [
        a_good,
        a_good,
        {
          claim_id: id2,
          call_ids: ["c2"],
          expected_fields: [{ key: "units", value: IntVal(12L), }],
        },
      ]
    }
    {
      answer_at: "2026-12-01T00:00:06Z",
      required_claims_total: 2,
      has_unparsed_factual_text: false,
      citations: [
        { claim_id: id2, role: "supporting", call_ids: ["c2"], },
        { claim_id: id1, role: "supporting", call_ids: ["c1"], },
      ],
      assertions,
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
  }

  let r_z = @trajectlint.verify_field_bindings(mk("z_first", "a_other", 0))
  let r_a = @trajectlint.verify_field_bindings(mk("a_first", "z_other", 0))
  assert_eq(r_z.claim_results[0].claim_pos, 1)
  assert_eq(r_z.claim_results[0].assertion_pos, Some(1))
  assert_eq(r_z.claim_results[0].citation_pos, Some(2))
  assert_eq(r_z.deferred_claims, 0)
  assert_eq(r_z.abstention_rate_bps, 0)
  assert_eq(r_z.task_completion_rate_bps, 5000)
  // Claim ID renaming invariance
  assert_eq(r_z, r_a)

  // Duplicate conflict order reversal invariance ([good, bad] vs [bad, good])
  let r_ab = @trajectlint.verify_field_bindings(mk("z_first", "a_other", 1))
  let r_ba = @trajectlint.verify_field_bindings(mk("z_first", "a_other", 2))
  assert_eq(r_ab.verdict, "MISMATCH")
  assert_eq(r_ab.verified_claims, 1)
  assert_eq(r_ab.mismatched_claims, 1)
  assert_eq(
    r_ab.claim_results[0].mismatch_reasons,
    r_ba.claim_results[0].mismatch_reasons,
  )
  assert_eq(r_ab.claim_results[0].assertion_positions, [1, 2])
  assert_eq(r_ba.claim_results[0].assertion_positions, [1, 2])
  assert_false(r_ab.claim_results[0].value_consistent)
  assert_false(r_ba.claim_results[0].value_consistent)

  // Same-value duplicate STILL disqualified from verified
  let r_same = @trajectlint.verify_field_bindings(mk("z_first", "a_other", 3))
  assert_eq(r_same.verdict, "MISMATCH")
  assert_eq(r_same.verified_claims, 1)
  assert_eq(r_same.mismatched_claims, 1)
  assert_true(
    r_same.claim_results[0].mismatch_reasons.contains(
      "duplicate_assertion_claim_id",
    ),
  )
}

///|
test "field_binding: strict required_claim_ids, non-padding, native validation parity, and 3-way dup" {
  // Explicit required_claim_ids: 1 required wrong, 1 extra verified -> MUST NOT pad completion!
  let s_in : @trajectlint.StrictAnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06Z",
    required_claim_ids: ["req_a", "req_b"],
    has_unparsed_factual_text: false,
    citations: [
      { claim_id: "req_a", role: "supporting", call_ids: ["c1"], },
      { claim_id: "extra_c", role: "supporting", call_ids: ["c2"], },
    ],
    assertions: [
      {
        claim_id: "req_a",
        call_ids: ["c1"],
        expected_fields: [{ key: "units", value: IntVal(99L), }],
      },
      {
        claim_id: "extra_c",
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
  let r_s = @trajectlint.verify_field_bindings_strict(s_in)
  assert_eq(r_s.denominator_mode, "explicit_required_ids")
  assert_eq(r_s.answered_claims, 2)
  assert_eq(r_s.verified_claims, 1)
  assert_eq(r_s.mismatched_claims, 1)
  assert_eq(r_s.deferred_claims, 1)
  assert_eq(r_s.task_completion_rate_bps, 0)
  assert_eq(r_s.abstention_rate_bps, 5000)

  // Negative required_claims_total -> MISMATCH, zero_or_invalid, NOT ALL_DEFERRED
  let neg_tot : @trajectlint.AnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06Z",
    required_claims_total: -1,
    has_unparsed_factual_text: false,
    citations: [],
    assertions: [],
    evidence: [],
  }
  let r_neg = @trajectlint.verify_field_bindings(neg_tot)
  assert_eq(r_neg.verdict, "MISMATCH")
  assert_eq(r_neg.denominator_mode, "zero_or_invalid")
  assert_eq(r_neg.deferred_claims, 0)
  assert_eq(r_neg.abstention_rate_bps, 0)

  // Negative decimal scale, empty field key, duplicate evidence field key
  let bad_native : @trajectlint.AnswerFieldCheckInput = {
    answer_at: "2026-12-01T00:00:06Z",
    required_claims_total: 1,
    has_unparsed_factual_text: false,
    citations: [{ claim_id: "c", role: "supporting", call_ids: ["e1"], }],
    assertions: [
      {
        claim_id: "c",
        call_ids: ["e1"],
        expected_fields: [
          { key: "p", value: DecimalVal(89L, -2), },
          { key: "", value: IntVal(1L), },
        ],
      },
    ],
    evidence: [
      {
        call_id: "e1",
        status: "success",
        delivered_at: "2026-12-01T00:00:06Z",
        fields: [
          { key: "p", value: DecimalVal(89L, 0), },
          { key: "p", value: DecimalVal(89L, 0), },
        ],
      },
    ],
  }
  let r_bn = @trajectlint.verify_field_bindings(bad_native)
  assert_eq(r_bn.verdict, "MISMATCH")
  assert_true(r_bn.mismatch_reasons.contains("negative_decimal_scale"))
  assert_true(r_bn.mismatch_reasons.contains("empty_field_key"))
  assert_true(r_bn.mismatch_reasons.contains("duplicate_evidence_field_key"))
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

  // Unknown stock evidence -> UNVERIFIABLE (answered=2, deferred=0, abstention=0)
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
  assert_eq(r_unk.answered_claims, 2)
  assert_eq(r_unk.verified_claims, 1)
  assert_eq(r_unk.unverifiable_claims, 1)
  assert_eq(r_unk.deferred_claims, 0)
  assert_eq(r_unk.task_completion_rate_bps, 5000)
  assert_eq(r_unk.abstention_rate_bps, 0)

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

  // 1ns late delivery -> temporal_available_ok == false, MISMATCH, abstention == 0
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
  assert_eq(r_late.deferred_claims, 0)
  assert_eq(r_late.abstention_rate_bps, 0)
}

///|
test "field_binding_json: full Int64 bounds, overflow rejection, strict required_claim_ids, dup keys" {
  let ok_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","required_claims_total":1,"has_unparsed_factual_text":false,"citations":[{"claim_id":"sale_price","role":"supporting","call_ids":["p1"]}],"assertions":[{"claim_id":"sale_price","call_ids":["p1"],"expected_fields":[{"key":"item_id","type":"int","value":13},{"key":"currency","type":"enum","value":"CNY"},{"key":"price_amount","type":"decimal","value":"89.00"}]}],"evidence":[{"call_id":"p1","status":"success","delivered_at":"2026-12-01T00:00:05Z","fields":[{"key":"item_id","type":"int","value":13},{"key":"currency","type":"enum","value":"CNY"},{"key":"price_amount","type":"decimal","value":"89"}]}]}
  let r = @trajectlint.verify_field_bindings_json(ok_json).unwrap()
  assert_eq(r.verdict, "VERIFIED")
  assert_eq(r.task_completion_rate_bps, 10000)

  // Int64 min (-9223372036854775808) & max (9223372036854775807)
  let min_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","required_claims_total":1,"has_unparsed_factual_text":false,"citations":[{"claim_id":"c","role":"supporting","call_ids":["e"]}],"assertions":[{"claim_id":"c","call_ids":["e"],"expected_fields":[{"key":"v","type":"int","value":"-9223372036854775808"},{"key":"d","type":"decimal","value":"-9223372036854775808.00"}]}],"evidence":[{"call_id":"e","status":"success","delivered_at":"2026-12-01T00:00:06Z","fields":[{"key":"v","type":"int","value":"-9223372036854775808"},{"key":"d","type":"decimal","value":"-9223372036854775808"}]}]}
  assert_eq(
    @trajectlint.verify_field_bindings_json(min_json).unwrap().verdict,
    "VERIFIED",
  )

  let max_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","required_claims_total":1,"has_unparsed_factual_text":false,"citations":[{"claim_id":"c","role":"supporting","call_ids":["e"]}],"assertions":[{"claim_id":"c","call_ids":["e"],"expected_fields":[{"key":"v","type":"int","value":"9223372036854775807"}]}],"evidence":[{"call_id":"e","status":"success","delivered_at":"2026-12-01T00:00:06Z","fields":[{"key":"v","type":"int","value":"9223372036854775807"}]}]}
  assert_eq(
    @trajectlint.verify_field_bindings_json(max_json).unwrap().verdict,
    "VERIFIED",
  )

  // Int64 min-1 and max+1 rejected
  let under_json = min_json.replace_all(
    old="-9223372036854775808",
    new="-9223372036854775809",
  )
  assert_true(@trajectlint.verify_field_bindings_json(under_json) is Err(_))
  let over_json = max_json.replace_all(
    old="9223372036854775807",
    new="9223372036854775808",
  )
  assert_true(@trajectlint.verify_field_bindings_json(over_json) is Err(_))

  // Duplicate JSON key rejected
  let dup_json =
    #|{"answer_at":"2026-12-01T00:00:06Z","answer_at":"2026-12-01T00:00:07Z","citations":[],"assertions":[],"evidence":[]}
  assert_true(
    @trajectlint.verify_field_bindings_json(dup_json)
    is Err("duplicate_json_key"),
  )

  // Explicit required_claim_ids mismatch rejected
  let bad_req =
    #|{"answer_at":"2026-12-01T00:00:06Z","required_claim_ids":["a","b"],"required_claims_total":1,"citations":[],"assertions":[],"evidence":[]}
  assert_true(
    @trajectlint.verify_field_bindings_json(bad_req)
    is Err("required_claims_total_mismatch"),
  )
}
