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
