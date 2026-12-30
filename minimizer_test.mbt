///|
fn build_synthetic_noisy_jsonl(noise_calls : Int32) -> String {
  let buf = StringBuilder()
  buf.write_string(
    "{\"id\":\"noisy_case\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"stock_1\",\"price_try1\",\"price_try2\"",
  )
  for i = 0; i < noise_calls; i = i + 1 {
    buf.write_string(",\"noise_")
    buf.write_string(i.to_string())
    buf.write_char('"')
  }
  buf.write_string(
    "],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"check order\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:06Z\",\"content\":\"in stock and price 89\",\"citations\":[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock_1\"],\"role\":\"supporting\"},{\"claim_id\":\"sale_price\",\"call_ids\":[\"price_try2\"],\"role\":\"supporting\"}],\"tool_calls\":[",
  )
  buf.write_string(
    "{\"call_id\":\"stock_1\",\"tool_name\":\"stock_lookup\",\"url\":\"https://shop.invalid/stock\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:00.500Z\",\"finished_at\":\"2026-12-01T00:00:02.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:02.500Z\",\"http_status\":200,\"content\":\"Synthetic inventory payload confirming twelve units available in warehouse A.\"},",
  )
  buf.write_string(
    "{\"call_id\":\"price_try1\",\"tool_name\":\"price_lookup\",\"url\":\"https://shop.invalid/price\",\"status\":\"failed\",\"started_at\":\"2026-12-01T00:00:01.000Z\",\"finished_at\":\"2026-12-01T00:00:03.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:03.200Z\",\"http_status\":504,\"error_snippet\":\"gateway timeout\"},",
  )
  buf.write_string(
    "{\"call_id\":\"price_try2\",\"tool_name\":\"price_lookup\",\"url\":\"https://shop.invalid/price\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:03.500Z\",\"finished_at\":\"2026-12-01T00:00:05.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:08.000Z\",\"retry_of\":\"price_try1\",\"http_status\":200,\"content\":\"Synthetic price payload confirming retail price eighty-nine effective today.\"}",
  )
  for i = 0; i < noise_calls; i = i + 1 {
    buf.write_string(",{\"call_id\":\"noise_")
    buf.write_string(i.to_string())
    buf.write_string(
      "\",\"tool_name\":\"aux_lookup\",\"url\":\"https://aux.invalid/item/",
    )
    buf.write_string(i.to_string())
    buf.write_string(
      "\",\"status\":\"success\",\"started_at\":\"2026-12-01T00:00:01.000Z\",\"finished_at\":\"2026-12-01T00:00:01.500Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:02.000Z\",\"http_status\":200,\"content\":\"Synthetic unrelated payload body exceeding sixty-four UTF-8 bytes for noise.\"}",
    )
  }
  buf.write_string("]}]}")
  buf.to_string()
}

///|
test "minimizer achieves >95% reduction while preserving strict schema, binding, and retry chain" {
  let jsonl = build_synthetic_noisy_jsonl(100)
  let rep = match
    @trajectlint.minimize_fault_jsonl(jsonl, "R08-FUTURE-EVIDENCE", 1337) {
    Ok(r) => r
    Err(e) => fail("minimize failed: " + e)
  }
  assert_eq(rep.original_calls, 103)
  assert_eq(rep.minimized_calls, 2)
  assert_true(rep.call_reduction_bps >= 9500)
  assert_true(rep.target_preserved)
  assert_true(rep.logical_binding_preserved)
  assert_true(rep.strict_schema_valid)
  assert_true(rep.no_new_synthetic_errors)
  assert_false(rep.is_global_minimum_proven)
  // Determinism check with identical seed
  let rep2 = @trajectlint.minimize_fault_jsonl(
    jsonl, "R08-FUTURE-EVIDENCE", 1337,
  ).unwrap()
  assert_eq(rep, rep2)
  // Zero raw identifier echo in diagnostic report
  let raw_json = @json.to_json(rep).stringify()
  assert_false(raw_json.contains("noisy_case"))
  assert_false(raw_json.contains("price_try"))
  assert_false(raw_json.contains("shop.invalid"))
}

///|
test "minimizer redacts PII before exporting reproducer and blocks R06 export" {
  let pii = "secret.person@corp.invalid"
  let dirty = build_synthetic_noisy_jsonl(20).replace(
    old="check order",
    new="check order and reply " + pii,
  )
  let env = match
    @trajectlint.minimize_fault_repro_jsonl(dirty, "R08-FUTURE-EVIDENCE", 42) {
    Ok(e) => e
    Err(err) => fail("repro failed: " + err)
  }
  assert_true(env.safe_to_write)
  assert_false(env.redacted_jsonl.contains(pii))
  assert_true(env.redacted_jsonl.contains("price_try1"))
  assert_true(env.redacted_jsonl.contains("price_try2"))
  // Privacy rule itself must NOT be exported
  let blocked = @trajectlint.minimize_fault_repro_jsonl(
    dirty, "R06-PII-EMAIL", 42,
  ).unwrap()
  assert_false(blocked.safe_to_write)
  assert_eq(blocked.redacted_jsonl, "")
}
