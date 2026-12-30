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
}
