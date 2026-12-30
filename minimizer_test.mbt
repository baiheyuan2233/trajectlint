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

///|
test "minimizer and diagnosis never invent R08-FUTURE-EVIDENCE on cross-row duplicate IDs" {
  let r1 = "{\"id\":\"order_a\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"stock\",\"price\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:06Z\",\"content\":\"a\",\"citations\":[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\"],\"role\":\"supporting\"},{\"claim_id\":\"sale_price\",\"call_ids\":[\"price\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"stock\",\"tool_name\":\"stock_lookup\",\"url\":\"https://shop.invalid/stock\",\"started_at\":\"2026-12-01T00:00:00.500Z\",\"finished_at\":\"2026-12-01T00:00:02.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:02.500Z\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic inventory record for item 13. Available in warehouse A, twelve units.\"},{\"call_id\":\"price\",\"tool_name\":\"price_lookup\",\"url\":\"https://shop.invalid/price\",\"started_at\":\"2026-12-01T00:00:01.500Z\",\"finished_at\":\"2026-12-01T00:00:03.500Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:08.000Z\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic price record for item 13. Current retail price is CNY 89 today.\"}]}]}"
  let r2 = r1
    .replace(old="order_a", new="order_b")
    .replace(old="08.000Z", new="05.000Z")
  let cross = r1 + "\n" + r2
  let cross_rev = r2 + "\n" + r1

  for batch in [cross, cross_rev] {
    let diag = @trajectlint.diagnose_causal_jsonl(batch).unwrap()
    assert_eq(diag.verdict, "HOLD")
    for tr in diag.trajectories {
      for rc in tr.root_causes {
        assert_true(rc.primary_rule != "R08-FUTURE-EVIDENCE")
      }
    }
    let env = @trajectlint.minimize_fault_repro_jsonl(
      batch, "R08-FUTURE-EVIDENCE", 1337,
    ).unwrap()
    assert_eq(env.report.status, "target_absent")
    assert_false(env.report.target_preserved)
    assert_false(env.safe_to_write)
    assert_eq(env.redacted_jsonl, "")
    // Empty target rule -> target_absent
    let empty_t = @trajectlint.minimize_fault_jsonl(batch, "", 1337).unwrap()
    assert_eq(empty_t.status, "target_absent")
    assert_false(empty_t.target_preserved)
  }

  // Cross-row duplicate conflict retains BOTH witness rows
  let dup_min = @trajectlint.minimize_fault_jsonl(
    cross, "R02-DUP-CALL-ID", 1337,
  ).unwrap()
  assert_eq(dup_min.minimized_rows, 2)
  assert_true(dup_min.target_preserved)
  assert_false(dup_min.is_global_minimum_proven)
}

///|
test "minimizer supports explicit coordinate selection with duplicate claim_ids" {
  let j = "{\"id\":\"dup_claim\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"early_c\",\"late_c\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:05Z\",\"content\":\"a\",\"citations\":[{\"claim_id\":\"same\",\"call_ids\":[\"early_c\"],\"role\":\"supporting\"},{\"claim_id\":\"same\",\"call_ids\":[\"late_c\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"early_c\",\"tool_name\":\"t\",\"url\":\"https://s.invalid/1\",\"started_at\":\"2026-12-01T00:00:01Z\",\"finished_at\":\"2026-12-01T00:00:02Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:03Z\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic valid body payload exceeding sixty-four UTF-8 bytes early.\"},{\"call_id\":\"late_c\",\"tool_name\":\"t\",\"url\":\"https://s.invalid/2\",\"started_at\":\"2026-12-01T00:00:01Z\",\"finished_at\":\"2026-12-01T00:00:02Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:08Z\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic valid body payload exceeding sixty-four UTF-8 bytes late.\"}]}]}"
  let picked = @trajectlint.minimize_fault_selected_jsonl(
    j, "R08-FUTURE-EVIDENCE", 1337, 1, 2, 2, 1,
  ).unwrap()
  assert_true(picked.target_preserved)
  assert_true(picked.logical_binding_preserved)
  assert_eq(picked.target_coordinate, "row[1].turn[2].citation[2].call[1]")
  let wrong = @trajectlint.minimize_fault_selected_jsonl(
    j, "R08-FUTURE-EVIDENCE", 1337, 1, 2, 1, 1,
  ).unwrap()
  assert_eq(wrong.status, "target_absent")
  assert_false(wrong.target_preserved)
}

///|
test "minimizer R02-DUP-CALL-ID respects sel_row, bounds, and retains both witnesses" {
  let r1 = "{\"id\":\"dup_r1\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"stock\",\"price\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-01T00:00:06Z\",\"content\":\"a\",\"citations\":[{\"claim_id\":\"in_stock\",\"call_ids\":[\"stock\"],\"role\":\"supporting\"},{\"claim_id\":\"sale_price\",\"call_ids\":[\"price\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"stock\",\"tool_name\":\"stock_lookup\",\"url\":\"https://shop.invalid/stock\",\"started_at\":\"2026-12-01T00:00:00.500Z\",\"finished_at\":\"2026-12-01T00:00:02.000Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:02.500Z\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic inventory record exceeding sixty-four UTF-8 bytes cleanly.\"},{\"call_id\":\"price\",\"tool_name\":\"price_lookup\",\"url\":\"https://shop.invalid/price\",\"started_at\":\"2026-12-01T00:00:01.500Z\",\"finished_at\":\"2026-12-01T00:00:03.500Z\",\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-01T00:00:08.000Z\",\"status\":\"success\",\"http_status\":200,\"content\":\"Synthetic price record exceeding sixty-four UTF-8 bytes cleanly.\"}]}]}"
  let r2 = r1.replace(old="dup_r1", new="dup_r2")
  let r3 = r1
    .replace(old="dup_r1", new="clean_r3")
    .replace_all(old="stock", new="inv")
    .replace_all(old="price", new="cost")
  let batch = r1 + "\n" + r2 + "\n" + r3
  // Row 3 does NOT participate in the duplicate conflict -> target_absent!
  let pick3 = @trajectlint.minimize_fault_selected_jsonl(
    batch, "R02-DUP-CALL-ID", 1337, 3, 0, 0, 0,
  ).unwrap()
  assert_eq(pick3.status, "target_absent")
  assert_false(pick3.target_preserved)
  // Row 1 and Row 2 both participate -> both retain 2 witness rows
  let pick1 = @trajectlint.minimize_fault_selected_jsonl(
    batch, "R02-DUP-CALL-ID", 1337, 1, 0, 0, 0,
  ).unwrap()
  assert_true(pick1.target_preserved)
  assert_eq(pick1.minimized_rows, 2)
  assert_eq(pick1.target_coordinate, "row[1]")
  let pick2 = @trajectlint.minimize_fault_selected_jsonl(
    batch, "R02-DUP-CALL-ID", 1337, 2, 0, 0, 0,
  ).unwrap()
  assert_true(pick2.target_preserved)
  assert_eq(pick2.minimized_rows, 2)
  assert_eq(pick2.target_coordinate, "row[2]")
  // Out-of-bounds coordinates -> target_absent
  let oob = @trajectlint.minimize_fault_selected_jsonl(
    batch, "R02-DUP-CALL-ID", 1337, 99, 0, 0, 0,
  ).unwrap()
  assert_eq(oob.status, "target_absent")
  assert_false(oob.target_preserved)
  let neg = @trajectlint.minimize_fault_selected_jsonl(
    batch, "R02-DUP-CALL-ID", 1337, -1, 0, 0, 0,
  ).unwrap()
  assert_eq(neg.status, "target_absent")
  assert_false(neg.target_preserved)
  // Two separate conflict groups: rows (1,2) share stock/price, rows (3,4) share inv/cost
  let r4 = r3.replace(old="clean_r3", new="dup_r4")
  let two_groups = r1 + "\n" + r2 + "\n" + r3 + "\n" + r4
  let g2 = @trajectlint.minimize_fault_selected_jsonl(
    two_groups, "R02-DUP-CALL-ID", 1337, 4, 0, 0, 0,
  ).unwrap()
  assert_true(g2.target_preserved)
  assert_eq(g2.minimized_rows, 2)
  assert_eq(g2.target_coordinate, "row[4]")
}
