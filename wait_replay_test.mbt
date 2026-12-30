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
  assert_eq(r.holdout_evaluation.split_status, "chronological_holdout")
  assert_eq(r.holdout_evaluation.train_row_count, 1)
  assert_eq(r.holdout_evaluation.eval_row_count, 1)
  assert_eq(r.holdout_evaluation.frozen_p90_budget_ms, 2000L)
  let p90 = r.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "percentile_budget_p90" })
    .unwrap()
  assert_eq(p90.budget_ms, 2000L)
  assert_eq(p90.latency_p99_ms, 0L)
  assert_eq(p90.residual_violations, 0)
  assert_eq(p90.projected_verdict, "GO")
  // Replacing day1 with a different late value (e.g. 09.000Z -> 3000ms budget) keeps eval metrics identical (0ms wait, GO)
  let day1b = day1.replace(old="08.000Z", new="09.000Z")
  let r2 = @trajectlint.compare_policies_jsonl(day1b + "\n" + day2).unwrap()
  let p90b = r2.policies
    .iter()
    .find_first(fn(x) { x.policy_id == "percentile_budget_p90" })
    .unwrap()
  assert_eq(p90b.budget_ms, 3000L)
  assert_eq(p90b.latency_p99_ms, 0L)
  assert_eq(p90b.residual_violations, 0)
  assert_eq(p90b.projected_verdict, "GO")
}
