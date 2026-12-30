///|
test "causal graph isolates retry-timeout-late-delivery root cause and path" {
  let jsonl = "{\"id\":\"order_complex\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"stock_1\",\"price_try1\",\"price_try2\",\"weather_1\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"check stock and price\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:06Z\",\"content\":\"in stock, price 89\",\"citations\":[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock_1\"],\"role\":\"supporting\"},{\"claim_id\":\"sale_price\",\"call_ids\":[\"price_try2\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"stock_1\",\"tool_name\":\"stock_lookup\",\"url\":\"https://shop.invalid/stock\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:00.500Z\",\"finished_at\":\"2026-12-01T00:00:02.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:02.500Z\",\"parallel_group\":\"g1\",\"http_status\":200,\"content\":\"Synthetic inventory record confirming twelve units available in warehouse A.\"},{\"call_id\":\"price_try1\",\"tool_name\":\"price_lookup\",\"url\":\"https://shop.invalid/price\",\"status\":\"failed\",\"started_at\":\"2026-12-01T00:00:01.000Z\",\"finished_at\":\"2026-12-01T00:00:03.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:03.200Z\",\"parallel_group\":\"g1\",\"http_status\":504,\"error_snippet\":\"gateway timeout\"},{\"call_id\":\"price_try2\",\"tool_name\":\"price_lookup\",\"url\":\"https://shop.invalid/price\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:03.500Z\",\"finished_at\":\"2026-12-01T00:00:05.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:08.000Z\",\"retry_of\":\"price_try1\",\"http_status\":200,\"content\":\"Synthetic price record confirming retail price eighty-nine effective today.\"},{\"call_id\":\"weather_1\",\"tool_name\":\"weather_lookup\",\"url\":\"https://shop.invalid/weather\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:01.000Z\",\"finished_at\":\"2026-12-01T00:00:04.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:09.000Z\",\"http_status\":200,\"content\":\"Synthetic weather payload unrelated to price citation and not cited anywhere.\"}]}]}"
  let report = match @trajectlint.diagnose_causal_jsonl(jsonl) {
    Ok(r) => r
    Err(e) => fail("diagnose failed: " + e)
  }
  assert_eq(report.verdict, "HOLD")
  assert_true(report.total_provable_violations >= 1)
  assert_true(report.total_candidate_root_causes >= 1)
  let tr = report.trajectories[0]
  assert_true(tr.is_dag)
  assert_eq(tr.cycle_count, 0)
  let mut saw_provable = false
  let mut saw_candidate = false
  for rc in tr.root_causes {
    if rc.epistemic is ProvableViolation &&
      rc.primary_rule == "R08-FUTURE-EVIDENCE" {
      saw_provable = true
      assert_true(rc.evidence_path_nodes.length() >= 2)
      assert_true(rc.affected_answer_nodes.length() == 1)
    }
    if rc.epistemic is CandidateRootCause &&
      rc.summary_code == "upstream_call_failed_then_retried" {
      saw_candidate = true
      assert_true(rc.upstream_root_node >= 0)
    }
  }
  assert_true(saw_provable)
  assert_true(saw_candidate)
  // Zero raw ID / URL / content echo check
  let raw_json = @json.to_json(report).stringify()
  assert_false(raw_json.contains("order_complex"))
  assert_false(raw_json.contains("price_try1"))
  assert_false(raw_json.contains("price_try2"))
  assert_false(raw_json.contains("shop.invalid"))
}

///|
test "causal graph detects retry cycle via iterative tarjan scc" {
  let jsonl = "{\"id\":\"cyc\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"c_a\",\"c_b\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"run\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:10Z\",\"content\":\"done\",\"citations\":[{\"claim_id\":\"k\",\"call_ids\":[\"c_a\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"c_a\",\"tool_name\":\"fetch\",\"url\":\"https://docs.invalid/a\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:01Z\",\"finished_at\":\"2026-12-01T00:00:02Z\",\"retry_of\":\"c_b\",\"http_status\":200,\"content\":\"Synthetic valid payload body exceeding sixty-four UTF-8 bytes for testing.\"},{\"call_id\":\"c_b\",\"tool_name\":\"fetch\",\"url\":\"https://docs.invalid/b\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:03Z\",\"finished_at\":\"2026-12-01T00:00:04Z\",\"retry_of\":\"c_a\",\"http_status\":200,\"content\":\"Synthetic valid payload body exceeding sixty-four UTF-8 bytes for testing.\"}]}]}"
  let report = match @trajectlint.diagnose_causal_jsonl(jsonl) {
    Ok(r) => r
    Err(e) => fail("cycle diagnose failed: " + e)
  }
  assert_eq(report.verdict, "HOLD")
  let tr = report.trajectories[0]
  assert_false(tr.is_dag)
  assert_true(tr.cycle_count >= 1)
  let mut saw_cycle_rc = false
  for rc in tr.root_causes {
    if rc.primary_rule == "R08-RETRY-CYCLE" && rc.epistemic is ProvableViolation {
      saw_cycle_rc = true
    }
  }
  assert_true(saw_cycle_rc)
}

///|
test "causal graph classifies missing delivery as insufficient evidence not provable violation" {
  let jsonl = "{\"id\":\"miss_del\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"c1\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:05Z\",\"content\":\"a\",\"citations\":[{\"claim_id\":\"k\",\"call_ids\":[\"c1\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"fetch\",\"url\":\"https://docs.invalid/a\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:01Z\",\"finished_at\":\"2026-12-01T00:00:02Z\",\"execution_mode\":\"async\",\"http_status\":200,\"content\":\"Synthetic valid payload body exceeding sixty-four UTF-8 bytes without delivery.\"}]}]}"
  let report = match @trajectlint.diagnose_causal_jsonl(jsonl) {
    Ok(r) => r
    Err(e) => fail("diagnose failed: " + e)
  }
  assert_eq(report.verdict, "HOLD")
  assert_eq(report.total_provable_violations, 0)
  assert_true(report.total_insufficient_evidence >= 1)
}

///|
test "temporal correlation alone creates inferred edge only and remains GO" {
  let jsonl = "{\"id\":\"temporal_only\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"early_c\",\"late_unrelated\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:05Z\",\"content\":\"cited early\",\"citations\":[{\"claim_id\":\"k\",\"call_ids\":[\"early_c\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"early_c\",\"tool_name\":\"fetch\",\"url\":\"https://docs.invalid/e\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:01Z\",\"finished_at\":\"2026-12-01T00:00:02Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:03Z\",\"http_status\":200,\"content\":\"Synthetic early payload body exceeding sixty-four UTF-8 bytes for citation.\"}]},{\"turn_index\":3,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:10Z\",\"content\":\"follow up\",\"citations\":[{\"claim_id\":\"k2\",\"call_ids\":[\"early_c\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"late_unrelated\",\"tool_name\":\"fetch\",\"url\":\"https://docs.invalid/u\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:06Z\",\"finished_at\":\"2026-12-01T00:00:07Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:08Z\",\"http_status\":200,\"content\":\"Synthetic unrelated payload body exceeding sixty-four UTF-8 bytes for turn 3.\"}]}]}"
  let report = match @trajectlint.diagnose_causal_jsonl(jsonl) {
    Ok(r) => r
    Err(e) => fail("diagnose failed: " + e)
  }
  assert_eq(report.verdict, "GO")
  assert_eq(report.total_provable_violations, 0)
  assert_true(report.trajectories[0].inferred_edge_count >= 1)
}

///|
test "cross-turn future reference flagged as provable violation and multiple alerts merge" {
  let jsonl = "{\"id\":\"xturn\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"future_c\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:03Z\",\"content\":\"ans1\",\"citations\":[{\"claim_id\":\"a1\",\"call_ids\":[\"future_c\"],\"role\":\"supporting\"},{\"claim_id\":\"a2\",\"call_ids\":[\"future_c\"],\"role\":\"supporting\"}]},{\"turn_index\":3,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:10Z\",\"content\":\"ans2\",\"citations\":[{\"claim_id\":\"a3\",\"call_ids\":[\"future_c\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"future_c\",\"tool_name\":\"fetch\",\"url\":\"https://docs.invalid/f\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:05Z\",\"finished_at\":\"2026-12-01T00:00:07Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:08Z\",\"http_status\":200,\"content\":\"Synthetic future payload exceeding sixty-four UTF-8 bytes returned in turn 3.\"}]}]}"
  let report = match @trajectlint.diagnose_causal_jsonl(jsonl) {
    Ok(r) => r
    Err(e) => fail("diagnose failed: " + e)
  }
  assert_eq(report.verdict, "HOLD")
  assert_true(report.total_provable_violations >= 1)
  let mut merged_count = 0
  for rc in report.trajectories[0].root_causes {
    if rc.primary_rule == "R08-FUTURE-EVIDENCE" &&
      rc.epistemic is ProvableViolation {
      if rc.grouped_alert_count > merged_count {
        merged_count = rc.grouped_alert_count
      }
    }
  }
  assert_true(merged_count >= 2)
}
