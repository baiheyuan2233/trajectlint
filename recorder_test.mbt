///|
test "recorder SDK: valid async trace produces GO and clean causal report" {
  let rec = @trajectlint.TraceRecorder::new("sdk_valid")
  rec.record_user_turn(1, "2026-12-01T00:00:00Z", "check warehouse stock")
  rec.record_tool_call(
    2,
    "root_call",
    "orchestrator",
    Success,
    url="https://sdk.invalid/root",
    started_at="2026-12-01T00:00:00.500Z",
    finished_at="2026-12-01T00:00:02.000Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:02.500Z",
    http_status=200,
    content="Synthetic orchestrator payload exceeding sixty-four UTF-8 bytes cleanly.",
  )
  rec.record_tool_call(
    2,
    "child_call",
    "stock_lookup",
    Success,
    parent_call_id="root_call",
    url="https://sdk.invalid/stock",
    started_at="2026-12-01T00:00:01.000Z",
    finished_at="2026-12-01T00:00:02.200Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:03.000Z",
    http_status=200,
    content="Synthetic inventory record exceeding sixty-four UTF-8 bytes cleanly.",
  )
  rec.record_assistant_answer(
    2,
    "2026-12-01T00:00:04Z",
    "Twelve units ready.",
    citations=[
      {
        claim_id: "stock_claim",
        citation_ids: ["child_call"],
        role: Supporting,
      },
    ],
  )
  let rep = match rec.audit_strict() {
    Ok(r) => r
    Err(e) => fail("audit_strict failed: " + e)
  }
  assert_true(rep.verdict is Go)
  let diag = rec.diagnose_causal().unwrap()
  assert_eq(diag.verdict, "GO")
  assert_eq(diag.total_provable_violations, 0)
}

///|
test "recorder SDK: late delivery triggers HOLD and missing delivery/citations emit unverifiable" {
  // 1. Late async delivery -> HOLD (R08-FUTURE-EVIDENCE) + retry root cause
  let late = @trajectlint.TraceRecorder::new("sdk_late")
  late.record_user_turn(1, "2026-12-01T00:00:00Z", "quote price")
  late.record_tool_call(
    2,
    "p_try1",
    "price_lookup",
    Failed,
    url="https://sdk.invalid/price",
    started_at="2026-12-01T00:00:01Z",
    finished_at="2026-12-01T00:00:02Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:02.500Z",
    http_status=504,
    error_snippet="timeout",
  )
  late.record_tool_call(
    2,
    "p_try2",
    "price_lookup",
    Success,
    url="https://sdk.invalid/price",
    started_at="2026-12-01T00:00:03Z",
    finished_at="2026-12-01T00:00:04Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:08Z",
    retry_of="p_try1",
    http_status=200,
    content="Synthetic price payload exceeding sixty-four UTF-8 bytes after retry.",
  )
  late.record_assistant_answer(2, "2026-12-01T00:00:05Z", "Price is 89.", citations=[
    { claim_id: "c_price", citation_ids: ["p_try2"], role: Supporting, },
  ])
  let ldiag = late.diagnose_causal().unwrap()
  assert_eq(ldiag.verdict, "HOLD")
  assert_true(ldiag.total_provable_violations >= 1)
  assert_true(ldiag.total_candidate_root_causes >= 1)

  // 2. Missing delivered_at -> NEVER fabricated; HOLD with InsufficientEvidence
  let miss_del = @trajectlint.TraceRecorder::new("sdk_miss_del")
  miss_del.record_user_turn(1, "2026-12-01T00:00:00Z", "check")
  miss_del.record_tool_call(
    2,
    "c1",
    "lookup",
    Success,
    url="https://sdk.invalid/a",
    started_at="2026-12-01T00:00:01Z",
    finished_at="2026-12-01T00:00:02Z",
    execution_mode=Async,
    http_status=200,
    content="Synthetic lookup payload exceeding sixty-four UTF-8 bytes with no delivery.",
  )
  miss_del.record_assistant_answer(2, "2026-12-01T00:00:05Z", "done", citations=[
    { claim_id: "k", citation_ids: ["c1"], role: Supporting, },
  ])
  let mdiag = miss_del.diagnose_causal().unwrap()
  assert_eq(mdiag.verdict, "HOLD")
  assert_true(mdiag.total_insufficient_evidence >= 1)

  // 3. Missing citations -> NEVER fabricated; HOLD with InsufficientEvidence
  let miss_cit = @trajectlint.TraceRecorder::new("sdk_miss_cit")
  miss_cit.record_user_turn(1, "2026-12-01T00:00:00Z", "check")
  miss_cit.record_assistant_answer(2, "2026-12-01T00:00:05Z", "done")
  let cdiag = miss_cit.diagnose_causal().unwrap()
  assert_eq(cdiag.verdict, "HOLD")
  assert_true(cdiag.total_insufficient_evidence >= 1)
}

///|
test "recorder SDK: separates parent_call_id from parallel_group across all 5 cases" {
  let body = "Synthetic SDK payload body exceeding sixty-four UTF-8 bytes cleanly for testing."

  // 1. Same-parent serial calls -> GO + explicit ParentChild edges
  let ser = @trajectlint.TraceRecorder::new("sdk_parent_serial")
  ser.record_user_turn(1, "2026-12-01T00:00:00Z", "q")
  ser.record_tool_call(
    2,
    "p",
    "root",
    Success,
    url="https://sdk.invalid/p",
    started_at="2026-12-01T00:00:01Z",
    finished_at="2026-12-01T00:00:02Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:02.2Z",
    http_status=200,
    content=body,
  )
  ser.record_tool_call(
    2,
    "c1",
    "sub",
    Success,
    parent_call_id="p",
    url="https://sdk.invalid/c1",
    started_at="2026-12-01T00:00:02.5Z",
    finished_at="2026-12-01T00:00:03Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:03.1Z",
    http_status=200,
    content=body,
  )
  ser.record_tool_call(
    2,
    "c2",
    "sub",
    Success,
    parent_call_id="p",
    url="https://sdk.invalid/c2",
    started_at="2026-12-01T00:00:03.2Z",
    finished_at="2026-12-01T00:00:04Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:04.1Z",
    http_status=200,
    content=body,
  )
  ser.record_assistant_answer(2, "2026-12-01T00:00:05Z", "ok", citations=[
    { claim_id: "k", citation_ids: ["c2"], role: Supporting, },
  ])
  let s_rep = ser.audit_strict().unwrap()
  assert_true(s_rep.verdict is Go)
  assert_false(ser.to_publishable_jsonl().contains("parallel_group"))
  assert_true(ser.to_paired_metadata_json().contains("trajectlint-recorder/v1"))
  let s_diag = ser.diagnose_causal().unwrap()
  assert_eq(s_diag.verdict, "GO")
  let has_pc = s_diag.trajectories[0].edges
    .iter()
    .any(fn(e) { e.kind is ParentChild })
  assert_true(has_pc)

  // 2. Same-parent overlapping calls WITHOUT explicit parallel_group -> HOLD (R01-CALL-OVERLAP)
  let ov = @trajectlint.TraceRecorder::new("sdk_parent_overlap_bad")
  ov.record_user_turn(1, "2026-12-01T00:00:00Z", "q")
  ov.record_tool_call(
    2,
    "p",
    "root",
    Success,
    url="https://sdk.invalid/p",
    started_at="2026-12-01T00:00:01Z",
    finished_at="2026-12-01T00:00:02Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:02.1Z",
    http_status=200,
    content=body,
  )
  ov.record_tool_call(
    2,
    "c1",
    "sub",
    Success,
    parent_call_id="p",
    url="https://sdk.invalid/c1",
    started_at="2026-12-01T00:00:02.5Z",
    finished_at="2026-12-01T00:00:04Z",
    execution_mode=Sync,
    http_status=200,
    content=body,
  )
  ov.record_tool_call(
    2,
    "c2",
    "sub",
    Success,
    parent_call_id="p",
    url="https://sdk.invalid/c2",
    started_at="2026-12-01T00:00:03Z",
    finished_at="2026-12-01T00:00:04.5Z",
    execution_mode=Sync,
    http_status=200,
    content=body,
  )
  ov.record_assistant_answer(2, "2026-12-01T00:00:05Z", "ok", citations=[
    { claim_id: "k", citation_ids: ["c2"], role: Supporting, },
  ])
  let ov_rep = ov.audit_strict().unwrap()
  assert_true(
    ov_rep.findings.iter().any(fn(f) { f.rule_id == "R01-CALL-OVERLAP" }),
  )

  // 3. Explicit parallel_group overlapping calls -> GO
  let pg = @trajectlint.TraceRecorder::new("sdk_explicit_parallel")
  pg.record_user_turn(1, "2026-12-01T00:00:00Z", "q")
  pg.record_tool_call(
    2,
    "p",
    "root",
    Success,
    url="https://sdk.invalid/p",
    started_at="2026-12-01T00:00:01Z",
    finished_at="2026-12-01T00:00:02Z",
    execution_mode=Sync,
    http_status=200,
    content=body,
  )
  pg.record_tool_call(
    2,
    "c1",
    "sub",
    Success,
    parent_call_id="p",
    parallel_group="fanout_1",
    url="https://sdk.invalid/c1",
    started_at="2026-12-01T00:00:02.5Z",
    finished_at="2026-12-01T00:00:04Z",
    execution_mode=Sync,
    http_status=200,
    content=body,
  )
  pg.record_tool_call(
    2,
    "c2",
    "sub",
    Success,
    parent_call_id="p",
    parallel_group="fanout_1",
    url="https://sdk.invalid/c2",
    started_at="2026-12-01T00:00:03Z",
    finished_at="2026-12-01T00:00:04.5Z",
    execution_mode=Sync,
    http_status=200,
    content=body,
  )
  pg.record_assistant_answer(2, "2026-12-01T00:00:05Z", "ok", citations=[
    { claim_id: "k", citation_ids: ["c2"], role: Supporting, },
  ])
  assert_true(pg.audit_strict().unwrap().verdict is Go)

  // 4. Missing parent -> HOLD (InsufficientEvidence, R08-MISSING-PARENT-CALL)
  let mp = @trajectlint.TraceRecorder::new("sdk_missing_parent")
  mp.record_user_turn(1, "2026-12-01T00:00:00Z", "q")
  mp.record_tool_call(
    2,
    "c1",
    "sub",
    Success,
    parent_call_id="ghost_parent",
    url="https://sdk.invalid/c1",
    started_at="2026-12-01T00:00:01Z",
    finished_at="2026-12-01T00:00:02Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:02.5Z",
    http_status=200,
    content=body,
  )
  mp.record_assistant_answer(2, "2026-12-01T00:00:05Z", "ok", citations=[
    { claim_id: "k", citation_ids: ["c1"], role: Supporting, },
  ])
  let mp_diag = mp.diagnose_causal().unwrap()
  assert_eq(mp_diag.verdict, "HOLD")
  assert_true(mp_diag.total_insufficient_evidence >= 1)

  // 5. Parent cycle (a -> b -> a) -> HOLD (ProvableViolation, is_dag == false)
  let cyc = @trajectlint.TraceRecorder::new("sdk_parent_cycle")
  cyc.record_user_turn(1, "2026-12-01T00:00:00Z", "q")
  cyc.record_tool_call(
    2,
    "a",
    "sub",
    Success,
    parent_call_id="b",
    url="https://sdk.invalid/a",
    started_at="2026-12-01T00:00:01Z",
    finished_at="2026-12-01T00:00:02Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:02.5Z",
    http_status=200,
    content=body,
  )
  cyc.record_tool_call(
    2,
    "b",
    "sub",
    Success,
    parent_call_id="a",
    url="https://sdk.invalid/b",
    started_at="2026-12-01T00:00:02.6Z",
    finished_at="2026-12-01T00:00:03Z",
    execution_mode=Async,
    delivered_at="2026-12-01T00:00:03.5Z",
    http_status=200,
    content=body,
  )
  cyc.record_assistant_answer(2, "2026-12-01T00:00:05Z", "ok", citations=[
    { claim_id: "k", citation_ids: ["a"], role: Supporting, },
  ])
  let cyc_diag = cyc.diagnose_causal().unwrap()
  assert_eq(cyc_diag.verdict, "HOLD")
  assert_false(cyc_diag.trajectories[0].is_dag)
  assert_true(
    cyc_diag.trajectories[0].root_causes
    .iter()
    .any(fn(rc) { rc.primary_rule == "R08-PARENT-CYCLE" }),
  )
}
