///|
fn replay_example() -> String {
  let sample =
    #|{"id":"sample","overall_status":"success","unresolved_items":[],"referenced_call_ids":["one"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-01-01T00:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-01-01T00:00:03Z","content":"private_marker","citations":[{"claim_id":"c","call_ids":["one"],"role":"supporting"}],"tool_calls":[{"call_id":"one","tool_name":"catalog","url":"https://shop.invalid/","status":"success","started_at":"2026-01-01T00:00:01Z","finished_at":"2026-01-01T00:00:02Z","execution_mode":"async","delivered_at":"2026-01-01T08:00:03.100000001+08:00","content":"This is a synthetic product description that exceeds the minimum valid body size.","http_status":200}]}]}
  sample
}

///|
test "replay: one nanosecond over a cap, with UTC offset and original verdict retained" {
  let r = match @trajectlint.replay_wait_jsonl(replay_example()) {
    Ok(value) => value
    Err(e) => fail(e)
  }
  assert_eq(r.details[0].wait_ms, 101)
  assert_eq(r.policies[0].verdict, "HOLD")
  assert_eq(r.policies[1].shifted_answers, 0)
  assert_eq(r.policies[1].timed_out_candidates, 1)
  assert_eq(r.policies[1].modeled_total_ms, 100L)
  assert_eq(r.policies[2].timeout_cost_ms, 0L)
  assert_eq(r.policies[2].shifted_answers, 1)
  assert_eq(r.policies[2].verdict, "GO")
  assert_eq(r.policies[2].wait_upper_ms, 101L)
  assert_eq(r.policies[0].late_edges, 1)
}

///|
test "replay: unrelated privacy blocker remains after delivery" {
  let r = match
    @trajectlint.replay_wait_jsonl(
      replay_example().replace(old="private_marker", new="x@trace.invalid"),
    ) {
    Ok(value) => value
    Err(e) => fail(e)
  }
  assert_eq(r.policies[5].late_edges, 0)
  assert_eq(r.policies[5].verdict, "HOLD")
  assert_true(r.policies[5].p0 > 0)
}

///|
test "replay: ambiguous calls never trigger a simulated delay" {
  let row = replay_example()
  let r = match @trajectlint.replay_wait_jsonl(row + "\n" + row) {
    Ok(value) => value
    Err(e) => fail(e)
  }
  assert_eq(r.candidates, 0)
  assert_eq(r.excluded, 2)
  assert_eq(r.policies[5].verdict, "HOLD")
}

///|
test "replay: invalid input produces fixed errors" {
  assert_true(@trajectlint.replay_wait_jsonl("  \n") is Err("empty"))
  assert_true(
    @trajectlint.replay_wait_jsonl("{\"private_marker\":42}") is Err("invalid"),
  )
}

///|
test "compare_policies: evaluates all 7 families, pareto frontier, and unverifiable retry" {
  let r = match @trajectlint.compare_policies_jsonl(replay_example()) {
    Ok(v) => v
    Err(e) => fail(e)
  }
  assert_eq(r.observed_verdict, "HOLD")
  assert_true(r.simulation_only)
  assert_true(!r.pareto_frontier_ids.is_empty())
  let mut saw_obs = false
  let mut saw_wait_all = false
  let mut saw_pct = false
  let mut saw_abstain = false
  let mut saw_partial = false
  let mut saw_retry_unverif = false
  for p in r.policies {
    assert_true(p.cannot_override_observed_hold)
    if p.family == "immediate_answer" && p.epistemic_class == "observed" {
      saw_obs = true
    }
    if p.family == "wait_all_required" {
      saw_wait_all = true
    }
    if p.family == "percentile_budget" {
      saw_pct = true
    }
    if p.family == "abstain_on_timeout" {
      saw_abstain = true
    }
    if p.family == "delay_claim_on_partial" {
      saw_partial = true
    }
    if p.family == "timeout_then_retry" {
      assert_eq(p.epistemic_class, "unverifiable_requires_rerun")
      assert_eq(p.projected_verdict, "HOLD")
      assert_false(p.pareto_optimal)
      saw_retry_unverif = true
    }
  }
  assert_true(
    saw_obs &&
    saw_wait_all &&
    saw_pct &&
    saw_abstain &&
    saw_partial &&
    saw_retry_unverif,
  )
  // Zero raw marker echo
  assert_false(@json.to_json(r).stringify().contains("private_marker"))
  // Single row percentile budget is explicitly non-independent & excluded from Pareto
  for p in r.policies {
    assert_true(p.unverifiable_count <= r.total_citations)
    if p.family == "percentile_budget" {
      assert_eq(p.budget_window_mode, "in_sample_single_row_not_independent")
      assert_false(p.pareto_optimal)
    }
  }
}

///|
test "compare_policies: late retry keeps HOLD and never emits zero-action GO" {
  let retry_late =
    #|{"id":"r_case","overall_status":"success","unresolved_items":[],"referenced_call_ids":["stock","price"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a","citations":[{"claim_id":"in_stock","call_ids":["stock"],"role":"supporting"},{"claim_id":"sale_price","call_ids":["price"],"role":"supporting"}],"tool_calls":[{"call_id":"stock","tool_name":"stock_lookup","url":"https://shop.invalid/stock","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:02.500Z","status":"success","http_status":200,"content":"Synthetic inventory record for item 13. Available in warehouse A, twelve units."},{"call_id":"price","tool_name":"stock_lookup","url":"https://shop.invalid/stock","started_at":"2026-12-01T00:00:02.500Z","finished_at":"2026-12-01T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08.000Z","status":"success","http_status":200,"content":"Synthetic price record for item 13. Current retail price is CNY 89 today.","retry_of":"stock"}]}]}
  let r = @trajectlint.compare_policies_jsonl(retry_late).unwrap()
  assert_eq(r.observed_verdict, "HOLD")
  for p in r.policies {
    assert_true(p.unverifiable_count <= r.total_citations)
    assert_eq(p.projected_verdict, "HOLD")
    assert_true(p.residual_violations >= 1)
    assert_true(p.unreplayable_late_citations >= 1)
  }
}

///|
test "compare_policies: cross-row duplicate bounds unverifiable_count <= total_citations" {
  let r1 =
    #|{"id":"a","overall_status":"success","unresolved_items":[],"referenced_call_ids":["c1"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06Z","content":"a","citations":[{"claim_id":"k","call_ids":["c1"],"role":"supporting"}],"tool_calls":[{"call_id":"c1","tool_name":"t","url":"https://s.invalid/1","started_at":"2026-12-01T00:00:01Z","finished_at":"2026-12-01T00:00:02Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08Z","status":"success","http_status":200,"content":"Synthetic valid payload exceeding sixty-four UTF-8 bytes row one."}]}]}
  let r2 = r1
    .replace(old="\"id\":\"a\"", new="\"id\":\"b\"")
    .replace(old="08Z", new="04Z")
  let r = @trajectlint.compare_policies_jsonl(r1 + "\n" + r2).unwrap()
  assert_eq(r.total_citations, 2)
  assert_eq(r.percentile_budget_window_mode, "non_independent_overlap_or_tie")
  for p in r.policies {
    assert_true(p.unverifiable_count <= r.total_citations)
    assert_eq(p.projected_verdict, "HOLD")
  }
}

///|
test "compare_policies: partial delivery 200ms/2000ms matches real re-audit at 100/500/2000ms" {
  let partial =
    #|{"id":"partial","overall_status":"success","unresolved_items":[],"referenced_call_ids":["stock","price"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a","citations":[{"claim_id":"in_stock","call_ids":["stock"],"role":"supporting"},{"claim_id":"sale_price","call_ids":["price"],"role":"supporting"}],"tool_calls":[{"call_id":"stock","tool_name":"stock_lookup","url":"https://shop.invalid/stock","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:06.200Z","status":"success","http_status":200,"content":"Synthetic inventory record for item 13. Available in warehouse A, with twelve units."},{"call_id":"price","tool_name":"price_lookup","url":"https://shop.invalid/price","started_at":"2026-12-01T00:00:01.500Z","finished_at":"2026-12-01T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08.000Z","status":"success","http_status":200,"content":"Synthetic price record for item 13. Current retail price is CNY 89, effective now."}]}]}
  let r = @trajectlint.compare_policies_jsonl(partial).unwrap()
  assert_eq(r.observed_verdict, "HOLD")
  for pair in [(100L, 2, 0), (500L, 1, 5000), (2000L, 0, 10000)] {
    let (cap, exp_late, exp_cov) = pair
    let pid = "fixed_wait_" + cap.to_string() + "ms"
    let p = r.policies.iter().find_first(fn(x) { x.policy_id == pid }).unwrap()
    assert_eq(p.late_evidence, exp_late)
    assert_eq(p.residual_violations, exp_late)
    assert_eq(p.evidence_coverage_bps, exp_cov)
    assert_eq(p.projected_verdict, if exp_late == 0 { "GO" } else { "HOLD" })
  }
  // Clean input: delay_claim_on_partial must return GO, never hardcoded HOLD
  let clean = partial
    .replace(old="06.200Z", new="02.500Z")
    .replace(old="08.000Z", new="05.000Z")
  let rc = @trajectlint.compare_policies_jsonl(clean).unwrap()
  for p in rc.policies {
    if p.family == "delay_claim_on_partial" {
      assert_eq(p.projected_verdict, "GO")
      assert_eq(p.deferred_citations, 0)
      assert_eq(p.deferred_claims, 0)
    }
  }
  // Multi-call single claim must defer atomically as 1 claim / 2 citations
  let grouped = partial.replace(
    old="[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\"],\"role\":\"supporting\"},{\"claim_id\":\"sale_price\",\"call_ids\":[\"price\"],\"role\":\"supporting\"}]",
    new="[{\"claim_id\":\"bundle\",\"call_ids\":[\"stock\",\"price\"],\"role\":\"supporting\"}]",
  )
  let ra = @trajectlint.compare_policies_jsonl(grouped).unwrap()
  let d500 = ra.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "delay_claim_on_partial_500ms" })
    .unwrap()
  assert_eq(d500.deferred_claims, 1)
  assert_eq(d500.deferred_citations, 2)
  assert_eq(d500.abstained_answers, 1)
  assert_eq(d500.projected_verdict, "HOLD")
}

///|
test "compare_policies: independent chronological holdout does not leak train into eval" {
  let day1 =
    #|{"id":"d1","overall_status":"success","unresolved_items":[],"referenced_call_ids":["s1","p1"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a","citations":[{"claim_id":"c1","call_ids":["s1"],"role":"supporting"},{"claim_id":"c2","call_ids":["p1"],"role":"supporting"}],"tool_calls":[{"call_id":"s1","tool_name":"st","url":"https://s.invalid/1","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:02.500Z","status":"success","http_status":200,"content":"Synthetic valid inventory record exceeding sixty-four UTF-8 bytes day one."},{"call_id":"p1","tool_name":"pr","url":"https://s.invalid/2","started_at":"2026-12-01T00:00:01.500Z","finished_at":"2026-12-01T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08.000Z","status":"success","http_status":200,"content":"Synthetic valid price record exceeding sixty-four UTF-8 bytes day one."}]}]}
  let day2 =
    #|{"id":"d2","overall_status":"success","unresolved_items":[],"referenced_call_ids":["s2","p2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-02T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-02T00:00:06.000Z","content":"a","citations":[{"claim_id":"c1","call_ids":["s2"],"role":"supporting"},{"claim_id":"c2","call_ids":["p2"],"role":"supporting"}],"tool_calls":[{"call_id":"s2","tool_name":"st","url":"https://s.invalid/1","started_at":"2026-12-02T00:00:00.500Z","finished_at":"2026-12-02T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-02T00:00:02.500Z","status":"success","http_status":200,"content":"Synthetic valid inventory record exceeding sixty-four UTF-8 bytes day two."},{"call_id":"p2","tool_name":"pr","url":"https://s.invalid/2","started_at":"2026-12-02T00:00:01.500Z","finished_at":"2026-12-02T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-02T00:00:05.000Z","status":"success","http_status":200,"content":"Synthetic valid price record exceeding sixty-four UTF-8 bytes day two."}]}]}
  let r = @trajectlint.compare_policies_jsonl(day1 + "\n" + day2).unwrap()
  assert_true(r.holdout_evaluation.split_independent)
  assert_true(r.holdout_evaluation.temporal_non_overlap)
  assert_false(r.holdout_evaluation.statistical_independence_proven)
  assert_eq(r.holdout_evaluation.split_status, "chronological_holdout")
  assert_eq(r.holdout_evaluation.train_row_count, 1)
  assert_eq(r.holdout_evaluation.eval_row_count, 1)
  assert_eq(r.holdout_evaluation.frozen_p90_budget_ms, 2000L)
  // Top-level full_batch cohort: fixed_wait_2000ms and percentile_budget_p90 (2000ms) MUST match!
  let full_fixed = r.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "fixed_wait_2000ms" })
    .unwrap()
  let full_p90 = r.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "percentile_budget_p90" })
    .unwrap()
  assert_eq(full_fixed.evaluation_scope, "full_batch")
  assert_eq(full_p90.evaluation_scope, "full_batch")
  assert_eq(full_p90.budget_ms, 2000L)
  assert_eq(full_fixed.observed_verdict, full_p90.observed_verdict)
  assert_eq(full_fixed.latency_p99_ms, full_p90.latency_p99_ms)
  assert_false(full_p90.pareto_optimal)
  // Holdout cohort: fixed_wait_2000ms and percentile_budget_p90 MUST match with 0ms wait / GO!
  let h_fixed = r.holdout_evaluation.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "fixed_wait_2000ms" })
    .unwrap()
  let h_p90 = r.holdout_evaluation.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "percentile_budget_p90" })
    .unwrap()
  assert_eq(h_p90.evaluation_scope, "holdout_eval")
  assert_eq(h_p90.budget_ms, 2000L)
  assert_eq(h_p90.latency_p99_ms, 0L)
  assert_eq(h_p90.residual_violations, 0)
  assert_eq(h_p90.projected_verdict, "GO")
  assert_eq(h_fixed.observed_verdict, h_p90.observed_verdict)
  assert_eq(h_fixed.latency_p99_ms, h_p90.latency_p99_ms)
  // Replacing day1 with a different late value (09.000Z -> 3000ms budget) keeps holdout eval identical (0ms, GO)
  let day1b = day1.replace(old="08.000Z", new="09.000Z")
  let r2 = @trajectlint.compare_policies_jsonl(day1b + "\n" + day2).unwrap()
  let p90b = r2.holdout_evaluation.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "percentile_budget_p90" })
    .unwrap()
  assert_eq(p90b.budget_ms, 3000L)
  assert_eq(p90b.latency_p99_ms, 0L)
  assert_eq(p90b.residual_violations, 0)
  assert_eq(p90b.projected_verdict, "GO")
}

///|
test "compare_policies_split: shared complete time-window validation catches all invalid splits" {
  let day1 =
    #|{"id":"d1","overall_status":"success","unresolved_items":[],"referenced_call_ids":["s1","p1"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a","citations":[{"claim_id":"c1","call_ids":["s1"],"role":"supporting"},{"claim_id":"c2","call_ids":["p1"],"role":"supporting"}],"tool_calls":[{"call_id":"s1","tool_name":"st","url":"https://s.invalid/1","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:02.500Z","status":"success","http_status":200,"content":"Synthetic valid inventory record exceeding sixty-four UTF-8 bytes day one."},{"call_id":"p1","tool_name":"pr","url":"https://s.invalid/2","started_at":"2026-12-01T00:00:01.500Z","finished_at":"2026-12-01T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08.000Z","status":"success","http_status":200,"content":"Synthetic valid price record exceeding sixty-four UTF-8 bytes day one."}]}]}
  let day2 = day1
    .replace_all(old="\"id\":\"d1\"", new="\"id\":\"d2\"")
    .replace_all(old="12-01", new="12-02")
    .replace_all(old="s1", new="s2")
    .replace_all(old="p1", new="p2")
    .replace_all(old="08.000Z", new="05.000Z")
  // 1. Forward strictly non-overlapping
  let fwd = @trajectlint.compare_policies_split_jsonl(day1, day2).unwrap()
  assert_true(fwd.holdout_evaluation.split_independent)
  assert_true(fwd.holdout_evaluation.temporal_non_overlap)
  assert_false(fwd.holdout_evaluation.statistical_independence_proven)
  assert_eq(fwd.holdout_evaluation.split_status, "chronological_holdout")
  // 2. Identical input -> NOT independent & excluded from Pareto
  let same = @trajectlint.compare_policies_split_jsonl(day1, day1).unwrap()
  assert_false(same.holdout_evaluation.split_independent)
  assert_eq(
    same.holdout_evaluation.split_status,
    "non_independent_overlap_or_tie",
  )
  let same_p90 = same.holdout_evaluation.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "percentile_budget_p90" })
    .unwrap()
  assert_false(same_p90.pareto_optimal)
  // 3. Reverse (future train -> past eval) -> NOT independent & excluded from Pareto
  let rev = @trajectlint.compare_policies_split_jsonl(day2, day1).unwrap()
  assert_false(rev.holdout_evaluation.split_independent)
  assert_eq(
    rev.holdout_evaluation.split_status,
    "non_independent_reverse_window",
  )
  let rev_p90 = rev.holdout_evaluation.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "percentile_budget_p90" })
    .unwrap()
  assert_false(rev_p90.pareto_optimal)
  // 4. Exact same instant tie (train delivery == eval start) -> NOT independent
  let tie_eval = day2.replace(
    old="2026-12-02T00:00:00.000Z",
    new="2026-12-01T00:00:08.000Z",
  )
  let tie = @trajectlint.compare_policies_split_jsonl(day1, tie_eval).unwrap()
  assert_false(tie.holdout_evaluation.split_independent)
  // 5. +1ms gap -> valid chronological_holdout
  let gap_eval = day2.replace(
    old="2026-12-02T00:00:00.000Z",
    new="2026-12-01T00:00:08.001Z",
  )
  let gap = @trajectlint.compare_policies_split_jsonl(day1, gap_eval).unwrap()
  assert_true(gap.holdout_evaluation.split_independent)
  // 6. Timezone equivalence (+08:00 equals Z) -> tie detected!
  let tz_eval = day2.replace(
    old="2026-12-02T00:00:00.000Z",
    new="2026-12-01T08:00:08.000+08:00",
  )
  let tz = @trajectlint.compare_policies_split_jsonl(day1, tz_eval).unwrap()
  assert_false(tz.holdout_evaluation.split_independent)
  // 7. Train final delivery crosses into eval window -> overlap detected!
  let cross_tr = day1.replace(
    old="2026-12-01T00:00:08.000Z",
    new="2026-12-02T00:00:00.100Z",
  )
  let cross = @trajectlint.compare_policies_split_jsonl(cross_tr, day2).unwrap()
  assert_false(cross.holdout_evaluation.split_independent)
  // 8. Missing async delivered_at -> incomplete_timestamps
  let no_del = day1.replace(
    old="\"delivered_at\":\"2026-12-01T00:00:08.000Z\",",
    new="",
  )
  let inc = @trajectlint.compare_policies_split_jsonl(no_del, day2).unwrap()
  assert_false(inc.holdout_evaluation.split_independent)
  assert_eq(
    inc.holdout_evaluation.split_status,
    "non_independent_incomplete_timestamps",
  )
  // 9. Unordered rows inside train/eval still work accurately
  let day1b = day1
    .replace_all(old="\"id\":\"d1\"", new="\"id\":\"d1b\"")
    .replace_all(old="2026-12-01T00:", new="2026-12-01T01:")
    .replace_all(old="s1", new="s1b")
    .replace_all(old="p1", new="p1b")
  let unord = @trajectlint.compare_policies_split_jsonl(
    day1b + "\n" + day1,
    day2,
  ).unwrap()
  assert_true(unord.holdout_evaluation.split_independent)
}

///|
test "replay_wait_partial matches compare_policies on 100/500/2000ms and legacy keeps label" {
  let partial =
    #|{"id":"partial","overall_status":"success","unresolved_items":[],"referenced_call_ids":["stock","price"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a","citations":[{"claim_id":"in_stock","call_ids":["stock"],"role":"supporting"},{"claim_id":"sale_price","call_ids":["price"],"role":"supporting"}],"tool_calls":[{"call_id":"stock","tool_name":"stock_lookup","url":"https://shop.invalid/stock","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:06.200Z","status":"success","http_status":200,"content":"Synthetic inventory record for item 13. Available in warehouse A, with twelve units."},{"call_id":"price","tool_name":"price_lookup","url":"https://shop.invalid/price","started_at":"2026-12-01T00:00:01.500Z","finished_at":"2026-12-01T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08.000Z","status":"success","http_status":200,"content":"Synthetic price record for item 13. Current retail price is CNY 89, effective now."}]}]}
  let leg = @trajectlint.replay_wait_jsonl(partial).unwrap()
  assert_eq(leg.wait_semantics, "legacy_all_or_nothing")
  assert_eq(leg.policies[2].late_edges, 2)
  let par = @trajectlint.replay_wait_partial_jsonl(partial).unwrap()
  let cmp = @trajectlint.compare_policies_jsonl(partial).unwrap()
  assert_eq(par.wait_semantics, "partial_delivery")
  assert_eq(cmp.wait_semantics, "partial_delivery")
  for pair in [(1, 100L, 2), (2, 500L, 1), (3, 2000L, 0)] {
    let (idx, cap, exp) = pair
    assert_eq(par.policies[idx].late_edges, exp)
    let p = cmp.policies
      .iter()
      .find_first(fn(x) {
        x.policy_id == "fixed_wait_" + cap.to_string() + "ms"
      })
      .unwrap()
    assert_eq(p.late_evidence, exp)
    assert_eq(par.policies[idx].verdict, p.projected_verdict)
  }
  // next_turn boundary: turn 3 at 07.000Z rescues +200ms without crossing 07.000Z
  let with_next = partial.replace(
    old="}]}]}",
    new="}]},{\"turn_index\":3,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:07.000Z\",\"content\":\"follow-up\"}]}",
  )
  let par_n = @trajectlint.replay_wait_partial_jsonl(with_next).unwrap()
  assert_eq(par_n.policies[2].late_edges, 1)
  assert_eq(par_n.policies[3].late_edges, 1)
}

///|
test "wait_first_delivery_280ms covers staged, timeout, simultaneous, reversed, atomic, and retry" {
  let mk = fn(
    d_stock : String,
    d_price : String,
    cites_json : String,
  ) -> String {
    "{\"id\":\"wf\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"stock\",\"price\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00.000Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:06.000Z\",\"content\":\"a\",\"citations\":" +
    cites_json +
    ",\"tool_calls\":[{\"call_id\":\"stock\",\"tool_name\":\"stock_lookup\",\"url\":\"https://shop.invalid/stock\",\"started_at\":\"2026-12-01T00:00:00.500Z\",\"finished_at\":\"2026-12-01T00:00:02.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"" +
    d_stock +
    "\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic inventory record for item 13 exceeding sixty-four UTF-8 bytes cleanly.\"},{\"call_id\":\"price\",\"tool_name\":\"price_lookup\",\"url\":\"https://shop.invalid/price\",\"started_at\":\"2026-12-01T00:00:01.000Z\",\"finished_at\":\"2026-12-01T00:00:03.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"" +
    d_price +
    "\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic price record for item 13 exceeding sixty-four UTF-8 bytes cleanly.\"}]}]}"
  }
  let two = "[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\"],\"role\":\"supporting\"},{\"claim_id\":\"sale_price\",\"call_ids\":[\"price\"],\"role\":\"supporting\"}]"
  let one = "[{\"claim_id\":\"bundle\",\"call_ids\":[\"stock\",\"price\"],\"role\":\"supporting\"}]"
  let pick = fn(s : String) {
    @trajectlint.compare_policies_jsonl(s).unwrap().policies
    .iter()
    .find_first(fn(x) { x.policy_id == "wait_first_delivery_280ms" })
    .unwrap()
  }
  // Staged (140ms / 440ms): rescues 1 claim
  let p_st = pick(
    mk("2026-12-01T00:00:06.140Z", "2026-12-01T00:00:06.440Z", two),
  )
  assert_eq(p_st.late_evidence, 1)
  assert_eq(p_st.ready_claims, 1)
  assert_eq(p_st.blocked_claims, 1)
  assert_eq(p_st.rescued_claims, 1)
  assert_eq(p_st.timeout_cost_ms, 0L)
  // First delivery timeout (350ms / 600ms)
  let p_to = pick(
    mk("2026-12-01T00:00:06.350Z", "2026-12-01T00:00:06.600Z", two),
  )
  assert_eq(p_to.late_evidence, 2)
  assert_eq(p_to.ready_claims, 0)
  assert_eq(p_to.rescued_claims, 0)
  assert_eq(p_to.timeout_cost_ms, 280L)
  // Simultaneous arrival (160ms / 160ms) -> GO
  let p_sim = pick(
    mk("2026-12-01T00:00:06.160Z", "2026-12-01T00:00:06.160Z", two),
  )
  assert_eq(p_sim.late_evidence, 0)
  assert_eq(p_sim.ready_claims, 2)
  assert_eq(p_sim.blocked_claims, 0)
  assert_eq(p_sim.projected_verdict, "GO")
  // Reversed order (stock 440ms, price 140ms) -> rescues 1 claim (sale_price)
  let p_rev = pick(
    mk("2026-12-01T00:00:06.440Z", "2026-12-01T00:00:06.140Z", two),
  )
  assert_eq(p_rev.late_evidence, 1)
  assert_eq(p_rev.ready_claims, 1)
  assert_eq(p_rev.rescued_claims, 1)
  // Single atomic 2-evidence claim (140ms / 440ms) -> still blocked!
  let p_grp = pick(
    mk("2026-12-01T00:00:06.140Z", "2026-12-01T00:00:06.440Z", one),
  )
  assert_eq(p_grp.late_evidence, 1)
  assert_eq(p_grp.ready_claims, 0)
  assert_eq(p_grp.blocked_claims, 1)
  assert_eq(p_grp.rescued_claims, 0)
  assert_eq(p_grp.wait_trigger_mode, "first_new_late_delivery")
  assert_eq(p_grp.claim_boundary_contract, "logical_claim_id_per_answer")
}

///|
test "partial wait ledger: exact single-counted cost across partial, next_turn, budget +-1ms, cross-day, and zero-wait" {
  let base =
    #|{"id":"ledger","overall_status":"success","unresolved_items":[],"referenced_call_ids":["stock","price"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a","citations":[{"claim_id":"in_stock","call_ids":["stock"],"role":"supporting"},{"claim_id":"sale_price","call_ids":["price"],"role":"supporting"}],"tool_calls":[{"call_id":"stock","tool_name":"stock_lookup","url":"https://shop.invalid/stock","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:06.140Z","status":"success","http_status":200,"content":"Synthetic inventory record for item 13 exceeding sixty-four UTF-8 bytes cleanly."},{"call_id":"price","tool_name":"price_lookup","url":"https://shop.invalid/price","started_at":"2026-12-01T00:00:01.500Z","finished_at":"2026-12-01T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08.000Z","status":"success","http_status":200,"content":"Synthetic price record for item 13 exceeding sixty-four UTF-8 bytes cleanly."}]}]}
  // partial at 0/100/500/2000ms: modeled_total_ms == wait_upper_ms, timeout_cost_ms <= modeled_total_ms
  let rp = @trajectlint.replay_wait_partial_jsonl(base).unwrap()
  let cmp = @trajectlint.compare_policies_jsonl(base).unwrap()
  for
    pair in [
      (0, 0L, 0L, 1, 0, 0),
      (1, 100L, 100L, 1, 0, 0),
      (2, 500L, 500L, 1, 0, 0),
      (3, 2000L, 0L, 0, 0, 1),
    ] {
    let (idx, exp_total, exp_to, exp_be, exp_nt, exp_dc) = pair
    let p = rp.policies[idx]
    assert_eq(p.wait_upper_ms, exp_total)
    assert_eq(p.modeled_total_ms, exp_total)
    assert_eq(p.timeout_cost_ms, exp_to)
    assert_true(p.timeout_cost_ms <= p.modeled_total_ms)
    assert_eq(p.budget_exhausted_count, exp_be)
    assert_eq(p.next_turn_interrupted_count, exp_nt)
    assert_eq(p.delivered_complete_count, exp_dc)
    assert_eq(p.unsimulatable_count, 0)
    assert_eq(p.extra_penalty_ms, 0L)
    if idx > 0 {
      let c = cmp.policies
        .iter()
        .find_first(fn(x) {
          x.policy_id == "fixed_wait_" + p.budget_ms.to_string() + "ms"
        })
        .unwrap()
      assert_eq(c.modeled_total_ms, exp_total)
      assert_eq(c.timeout_cost_ms, exp_to)
      assert_eq(c.latency_p95_ms, exp_total)
    }
  }
  // next_turn boundaries: +1ms, +101ms, +141ms, +500ms, +501ms at cap=500ms
  for
    nt_pair in [
      ("2026-12-01T00:00:06.001Z", 0L, 0L, 1, 0),
      ("2026-12-01T00:00:06.101Z", 100L, 100L, 1, 0),
      ("2026-12-01T00:00:06.141Z", 140L, 140L, 1, 0),
      ("2026-12-01T00:00:06.500Z", 499L, 499L, 1, 0),
      ("2026-12-01T00:00:06.501Z", 500L, 500L, 0, 1),
    ] {
    let (next_ts, exp_wait, exp_to, exp_nt, exp_be) = nt_pair
    let inp = base.replace(
      old="}]}]}",
      new="}]},{\"turn_index\":3,\"role\":\"user\",\"timestamp\":\"" +
        next_ts +
        "\",\"content\":\"next\"}]}",
    )
    let r = @trajectlint.replay_wait_partial_jsonl(inp).unwrap()
    let p500 = r.policies[2]
    assert_eq(p500.budget_ms, 500)
    assert_eq(p500.wait_upper_ms, exp_wait)
    assert_eq(p500.modeled_total_ms, exp_wait)
    assert_eq(p500.timeout_cost_ms, exp_to)
    assert_eq(p500.next_turn_interrupted_count, exp_nt)
    assert_eq(p500.budget_exhausted_count, exp_be)
  }
  // budget +-1ms (499ms / 500ms / 501ms / 500.000001ms)
  for
    b_pair in [
      ("2026-12-01T00:00:06.499Z", 499L, 0L, 0, 1),
      ("2026-12-01T00:00:06.500Z", 500L, 0L, 0, 1),
      ("2026-12-01T00:00:06.501Z", 500L, 500L, 1, 0),
      ("2026-12-01T00:00:06.500000001Z", 500L, 500L, 1, 0),
    ] {
    let (del_ts, exp_wait, exp_to, exp_be, exp_dc) = b_pair
    let inp = base
      .replace(old="06.140Z", new="02.500Z")
      .replace(
        old="08.000Z",
        new=del_ts.replace(old="2026-12-01T00:00:", new=""),
      )
    let r = @trajectlint.replay_wait_partial_jsonl(inp).unwrap()
    let p500 = r.policies[2]
    assert_eq(p500.modeled_total_ms, exp_wait)
    assert_eq(p500.timeout_cost_ms, exp_to)
    assert_eq(p500.budget_exhausted_count, exp_be)
    assert_eq(p500.delivered_complete_count, exp_dc)
  }
  // Cross-day rollover at midnight (stock +140ms, price +1000ms)
  let xday = base
    .replace(old="2026-12-01T00:00:00.000Z", new="2026-12-01T23:59:50.000Z")
    .replace(old="2026-12-01T00:00:06.000Z", new="2026-12-01T23:59:59.800Z")
    .replace(old="2026-12-01T00:00:00.500Z", new="2026-12-01T23:59:51.000Z")
    .replace(old="2026-12-01T00:00:02.000Z", new="2026-12-01T23:59:52.000Z")
    .replace(old="2026-12-01T00:00:01.500Z", new="2026-12-01T23:59:51.500Z")
    .replace(old="2026-12-01T00:00:03.500Z", new="2026-12-01T23:59:53.000Z")
    .replace(old="2026-12-01T00:00:06.140Z", new="2026-12-01T23:59:59.940Z")
    .replace(old="2026-12-01T00:00:08.000Z", new="2026-12-02T00:00:00.800Z")
  let rx = @trajectlint.replay_wait_partial_jsonl(xday).unwrap()
  assert_eq(rx.policies[2].modeled_total_ms, 500L)
  assert_eq(rx.policies[2].timeout_cost_ms, 500L)
  assert_eq(rx.policies[2].late_edges, 1)
  assert_eq(rx.policies[3].modeled_total_ms, 1000L)
  assert_eq(rx.policies[3].timeout_cost_ms, 0L)
  assert_eq(rx.policies[3].late_edges, 0)
  assert_eq(rx.policies[3].verdict, "GO")
  // Multi-answer mixed batch: on-time + delivered_in_cap + budget_exhausted + next_turn_interrupted + unsimulatable
  let r_on = base
    .replace_all(old="\"id\":\"ledger\"", new="\"id\":\"r_on\"")
    .replace_all(old="\"stock\"", new="\"s_on\"")
    .replace_all(old="\"price\"", new="\"p_on\"")
    .replace_all(old="06.140Z", new="02.500Z")
    .replace_all(old="08.000Z", new="05.000Z")
  let r_dc = base
    .replace_all(old="\"id\":\"ledger\"", new="\"id\":\"r_dc\"")
    .replace_all(old="\"stock\"", new="\"s_dc\"")
    .replace_all(old="\"price\"", new="\"p_dc\"")
    .replace_all(old="06.140Z", new="06.100Z")
    .replace_all(old="08.000Z", new="06.300Z")
  let r_be = base
    .replace_all(old="\"id\":\"ledger\"", new="\"id\":\"r_be\"")
    .replace_all(old="\"stock\"", new="\"s_be\"")
    .replace_all(old="\"price\"", new="\"p_be\"")
  let r_nt = base
    .replace_all(old="\"id\":\"ledger\"", new="\"id\":\"r_nt\"")
    .replace_all(old="\"stock\"", new="\"s_nt\"")
    .replace_all(old="\"price\"", new="\"p_nt\"")
    .replace(
      old="}]}]}",
      new="}]},{\"turn_index\":3,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:06.101Z\",\"content\":\"next\"}]}",
    )
  let r_un = base
    .replace_all(old="\"id\":\"ledger\"", new="\"id\":\"r_un\"")
    .replace_all(old="\"stock\"", new="\"s_un\"")
    .replace_all(old="\"price\"", new="\"p_un\"")
    .replace(old="\"delivered_at\":\"2026-12-01T00:00:08.000Z\",", new="")
  let mix = r_on + "\n" + r_dc + "\n" + r_be + "\n" + r_nt + "\n" + r_un
  let rm = @trajectlint.replay_wait_partial_jsonl(mix).unwrap()
  let pm = rm.policies[2] // cap=500ms
  // advance = 0 (on-time) + 300 (dc) + 500 (be) + 100 (nt) + 0 (un) = 900
  // timeout = 0 + 0 + 500 + 100 + 0 = 600
  assert_eq(pm.modeled_total_ms, 900L)
  assert_eq(pm.wait_upper_ms, 900L)
  assert_eq(pm.timeout_cost_ms, 600L)
  assert_eq(pm.delivered_complete_count, 2)
  assert_eq(pm.budget_exhausted_count, 1)
  assert_eq(pm.next_turn_interrupted_count, 1)
  assert_eq(pm.unsimulatable_count, 1)
}

///|
test "claim atomicity: split duplicate claim_id matches atomic; cross-answer reuse and already semantics" {
  let atomic_case =
    #|{"id":"cl_a","overall_status":"success","unresolved_items":[],"referenced_call_ids":["stock","price"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a","citations":[{"claim_id":"in_stock","call_ids":["stock","price"],"role":"supporting"}],"tool_calls":[{"call_id":"stock","tool_name":"stock_lookup","url":"https://shop.invalid/stock","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:06.140Z","status":"success","http_status":200,"content":"Synthetic inventory record for item 13 exceeding sixty-four UTF-8 bytes cleanly."},{"call_id":"price","tool_name":"price_lookup","url":"https://shop.invalid/price","started_at":"2026-12-01T00:00:01.500Z","finished_at":"2026-12-01T00:00:03.500Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:08.000Z","status":"success","http_status":200,"content":"Synthetic price record for item 13 exceeding sixty-four UTF-8 bytes cleanly."}]}]}
  let split = atomic_case.replace(
    old="[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\",\"price\"],\"role\":\"supporting\"}]",
    new="[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\"],\"role\":\"supporting\"},{\"claim_id\":\"in_stock\",\"call_ids\":[\"price\"],\"role\":\"supporting\"}]",
  )
  let ra = @trajectlint.compare_policies_jsonl(atomic_case).unwrap()
  let rs = @trajectlint.compare_policies_jsonl(split).unwrap()
  for
    pid in [
      "wait_first_delivery_280ms", "fixed_wait_500ms", "delay_claim_on_partial_500ms",
      "abstain_on_timeout_500ms",
    ] {
    let pa = ra.policies
      .iter()
      .find_first(fn(x) { x.policy_id == pid })
      .unwrap()
    let ps = rs.policies
      .iter()
      .find_first(fn(x) { x.policy_id == pid })
      .unwrap()
    assert_eq(ps.ready_claims, pa.ready_claims)
    assert_eq(ps.blocked_claims, pa.blocked_claims)
    assert_eq(ps.rescued_claims, pa.rescued_claims)
    assert_eq(ps.deferred_claims, pa.deferred_claims)
    assert_eq(ps.deferred_citations, pa.deferred_citations)
    assert_eq(ps.abstained_answers, pa.abstained_answers)
    assert_eq(ps.pareto_optimal, pa.pareto_optimal)
  }
  let s_wf = rs.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "wait_first_delivery_280ms" })
    .unwrap()
  assert_eq(s_wf.ready_claims, 0)
  assert_eq(s_wf.blocked_claims, 1)
  let s_dcp = rs.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "delay_claim_on_partial_500ms" })
    .unwrap()
  assert_eq(s_dcp.deferred_claims, 1)
  assert_eq(s_dcp.deferred_citations, 2)
  assert_eq(s_dcp.abstained_answers, 1)
  // Empty claim_id entries stay independent
  let anon = atomic_case.replace(
    old="[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\",\"price\"],\"role\":\"supporting\"}]",
    new="[{\"claim_id\":\"\",\"call_ids\":[\"stock\"],\"role\":\"supporting\"},{\"claim_id\":\"\",\"call_ids\":[\"price\"],\"role\":\"supporting\"}]",
  )
  let rn = @trajectlint.compare_policies_jsonl(anon).unwrap()
  let n_wf = rn.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "wait_first_delivery_280ms" })
    .unwrap()
  assert_eq(n_wf.ready_claims, 1)
  assert_eq(n_wf.blocked_claims, 1)
  // Cross-answer reuse of same claim_id is independent
  let cross_ans =
    #|{"id":"cl_x","overall_status":"success","unresolved_items":[],"referenced_call_ids":["stock","price"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-01T00:00:00.000Z","content":"q1"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-01T00:00:06.000Z","content":"a1","citations":[{"claim_id":"shared","call_ids":["stock"],"role":"supporting"}],"tool_calls":[{"call_id":"stock","tool_name":"stock_lookup","url":"https://shop.invalid/stock","started_at":"2026-12-01T00:00:00.500Z","finished_at":"2026-12-01T00:00:02.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:02.500Z","status":"success","http_status":200,"content":"Synthetic inventory record for item 13 exceeding sixty-four UTF-8 bytes cleanly."}]},{"turn_index":3,"role":"assistant","timestamp":"2026-12-01T00:00:07.000Z","content":"a2","citations":[{"claim_id":"shared","call_ids":["price"],"role":"supporting"}],"tool_calls":[{"call_id":"price","tool_name":"price_lookup","url":"https://shop.invalid/price","started_at":"2026-12-01T00:00:02.000Z","finished_at":"2026-12-01T00:00:04.000Z","execution_mode":"async","delivered_at":"2026-12-01T00:00:09.000Z","status":"success","http_status":200,"content":"Synthetic price record for item 13 exceeding sixty-four UTF-8 bytes cleanly."}]}]}
  let rx = @trajectlint.compare_policies_jsonl(cross_ans).unwrap()
  let x_imm = rx.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "immediate_answer" })
    .unwrap()
  assert_eq(x_imm.ready_claims, 1)
  assert_eq(x_imm.blocked_claims, 1)
  // `already` case: first already delivered before t_ans, second is +2000ms late
  // Under `first_new_late_delivery`, wait_first_delivery_280ms waits 280ms (budget_exhausted)
  let already = atomic_case
    .replace(
      old="[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\",\"price\"],\"role\":\"supporting\"}]",
      new="[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\"],\"role\":\"supporting\"},{\"claim_id\":\"sale_price\",\"call_ids\":[\"price\"],\"role\":\"supporting\"}]",
    )
    .replace(old="06.140Z", new="02.500Z")
  let ral = @trajectlint.compare_policies_jsonl(already).unwrap()
  let al_wf = ral.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "wait_first_delivery_280ms" })
    .unwrap()
  assert_eq(al_wf.wait_trigger_mode, "first_new_late_delivery")
  assert_eq(al_wf.modeled_total_ms, 280L)
  assert_eq(al_wf.timeout_cost_ms, 280L)
  assert_eq(al_wf.budget_exhausted_count, 1)
  assert_eq(al_wf.ready_claims, 1)
  assert_eq(al_wf.blocked_claims, 1)
}
