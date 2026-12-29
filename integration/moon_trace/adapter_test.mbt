///|
fn has_rule(
  rep : @trajectlint_moon_trace.MoonTraceBatchReport,
  rule_id : String,
) -> Bool {
  for i = 0; i < rep.findings.length(); i = i + 1 {
    if rep.findings[i].rule_id == rule_id {
      return true
    }
  }
  false
}

///|
test "scoped IDs allow cross-trace span_1/span_2 reuse while isolating raw IDs" {
  let two =
    #|{"id":"trace_aaa","root_span_id":"span_1","start_time_ms":1000,"end_time_ms":1010,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_aaa","name":"agent.run","start_time_ms":1000,"end_time_ms":1010,"duration_ms":10,"input":"hello","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]},"span_2":{"id":"span_2","parent_id":"span_1","trace_id":"trace_aaa","name":"tool.fetch","start_time_ms":1001,"end_time_ms":1005,"duration_ms":4,"input":"clean","output":"done","status":"Ok","error_message":null,"metadata":{},"events":[{"timestamp_ms":1002,"name":"recv","data":"review@example.org"}]}}}
    #|{"id":"trace_bbb","root_span_id":"span_1","start_time_ms":2000,"end_time_ms":2010,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_bbb","name":"agent.run","start_time_ms":2000,"end_time_ms":2011,"duration_ms":11,"input":"hello","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]},"span_2":{"id":"span_2","parent_id":"span_1","trace_id":"trace_bbb","name":"tool.fetch","start_time_ms":2001,"end_time_ms":2005,"duration_ms":4,"input":"192.0.2.45","output":"done","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(two) {
    Ok(rep) => {
      assert_eq(rep.traces, 2)
      assert_eq(rep.spans, 4)
      assert_eq(rep.unique_trace_ids, 2)
      assert_eq(rep.unique_local_span_ids, 2)
      assert_eq(rep.false_cross_trace_dups, 0)
      assert_eq(rep.structure_verdict, "GO")
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_eq(rep.delta_0ms, 1)
      assert_eq(rep.delta_1ms, 1)
      assert_eq(rep.privacy.ip_leaks, 1)
      assert_eq(rep.privacy.example_emails_observed, 1)
      assert_eq(rep.privacy.email_leaks, 0)
      assert_eq(rep.answer_provenance_status, "unavailable")
      assert_eq(rep.answer_provenance_not_applicable, true)
      let js = @trajectlint_moon_trace.render_batch_report_json(rep)
      assert_true(!js.contains("trace_aaa"))
      assert_true(!js.contains("trace_bbb"))
      assert_true(!js.contains("192.0.2.45"))
      assert_true(!js.contains("review@example.org"))
    }
    Err(e) => fail(e)
  }
}

///|
test "detects missing parent, parent cycle, clock skew, running, skipped, missing end, dup raw key" {
  let missing_parent =
    #|{"id":"t1","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":"ghost","trace_id":"t1","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"","output":"","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(missing_parent) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_true(has_rule(rep, "MT-MISSING-PARENT"))
    }
    Err(e) => fail(e)
  }

  let cycle =
    #|{"id":"t2","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":"s2","trace_id":"t2","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"","output":"","status":"Ok","error_message":null,"metadata":{},"events":[]},"s2":{"id":"s2","parent_id":"s1","trace_id":"t2","name":"tool.a","start_time_ms":105,"end_time_ms":110,"duration_ms":5,"input":"","output":"","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(cycle) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_true(has_rule(rep, "MT-PARENT-CYCLE"))
    }
    Err(e) => fail(e)
  }

  let skew_run_skip =
    #|{"id":"t3","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t3","name":"agent.run","start_time_ms":120,"end_time_ms":110,"duration_ms":0,"input":"","output":"","status":"Running","error_message":null,"metadata":{},"events":[]},"s2":{"id":"s2","parent_id":"s1","trace_id":"t3","name":"other","start_time_ms":105,"end_time_ms":null,"duration_ms":null,"input":"","output":"","status":"Skipped","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(skew_run_skip) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.running_spans, 1)
      assert_eq(rep.skipped_spans, 1)
      assert_eq(rep.missing_end_spans, 1)
      assert_eq(rep.generic_spans, 1)
      assert_true(has_rule(rep, "MT-CLOCK-SKEW"))
      assert_true(has_rule(rep, "MT-SPAN-RUNNING"))
      assert_true(has_rule(rep, "MT-SPAN-SKIPPED"))
      assert_true(has_rule(rep, "MT-MISSING-END"))
    }
    Err(e) => fail(e)
  }

  let dup_raw =
    #|{"id":"t4","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t4","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"","output":"","status":"Ok","error_message":null,"metadata":{},"events":[]},"s1":{"id":"s1","parent_id":null,"trace_id":"t4","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"","output":"","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(dup_raw) {
    Ok(rep) => {
      assert_eq(rep.dup_span_keys, 1)
      assert_eq(rep.structure_verdict, "HOLD")
      assert_true(has_rule(rep, "MT-DUP-SPAN-KEY"))
    }
    Err(e) => fail(e)
  }
}

///|
test "detects metadata/event PII, real org emails, and uncertain redaction without echo" {
  let dirty =
    #|{"id":"t_priv","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_priv","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"contact staff@ietf.org","output":"-----BEGIN PRIVATE KEY----- truncated","status":"Ok","error_message":null,"metadata":{"owner_email":"dev@w3.org"},"events":[{"timestamp_ms":110,"name":"err","data":"C:\\Users\\alice\\secret.txt"}]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(dirty) {
    Ok(rep) => {
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_eq(rep.privacy.email_leaks, 2)
      assert_eq(rep.privacy.path_leaks, 1)
      assert_eq(rep.privacy.uncertain_redactions, 1)
      let js = @trajectlint_moon_trace.render_batch_report_json(rep)
      assert_true(!js.contains("staff@ietf.org"))
      assert_true(!js.contains("dev@w3.org"))
      assert_true(!js.contains("alice\\secret.txt"))
    }
    Err(e) => fail(e)
  }
}

///|
test "sidecar explicit-citation controls: valid GO, future HOLD, missing HOLD, duplicate HOLD" {
  let valid =
    #|{"id":"sc_ok","overall_status":"success","unresolved_items":[],"referenced_call_ids":["c1"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Run fetch."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Done.","citations":[{"claim_id":"k1","call_ids":["c1"],"role":"supporting"}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic sidecar response payload with sufficient UTF-8 bytes for verification."}]}]}
  match @trajectlint_moon_trace.audit_sidecar_provenance(valid) {
    Ok(r) => {
      assert_eq(r.verdict, @tl.Verdict::Go)
      assert_eq(r.summary.verified_citations, 1)
    }
    Err(e) => fail(e)
  }

  let future =
    #|{"id":"sc_future","overall_status":"success","unresolved_items":[],"referenced_call_ids":["c1","c2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Compare."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:04Z","content":"Cites c2 early.","citations":[{"claim_id":"k1","call_ids":["c2"],"role":"supporting"}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic sidecar response payload one with sufficient UTF-8 bytes for checks."}]},{"turn_index":3,"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"Fetch c2."},{"turn_index":4,"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"Done.","citations":[{"claim_id":"k2","call_ids":["c2"],"role":"supporting"}],"tool_calls":[{"call_id":"c2","tool_name":"http_fetch","url":"https://docs.invalid/2","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic sidecar response payload two with sufficient UTF-8 bytes for checks."}]}]}
  match @trajectlint_moon_trace.audit_sidecar_provenance(future) {
    Ok(r) => {
      assert_eq(r.verdict, @tl.Verdict::Hold)
      let mut saw = false
      for i = 0; i < r.findings.length(); i = i + 1 {
        if r.findings[i].rule_id == "R08-FUTURE-EVIDENCE" {
          saw = true
        }
      }
      assert_true(saw)
    }
    Err(e) => fail(e)
  }

  let missing =
    #|{"id":"sc_missing","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Hi."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Answer without citations.","tool_calls":[]}]}
  match @trajectlint_moon_trace.audit_sidecar_provenance(missing) {
    Ok(r) => {
      assert_eq(r.verdict, @tl.Verdict::Hold)
      assert_eq(r.summary.turns_missing_citations, 1)
    }
    Err(e) => fail(e)
  }

  let dup =
    #|{"id":"sc_dup","overall_status":"success","unresolved_items":[],"referenced_call_ids":["c1"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Go."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:06Z","content":"Done.","citations":[{"claim_id":"k1","call_ids":["c1"],"role":"supporting"}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:02Z","http_status":200,"content":"Synthetic sidecar payload alpha with sufficient UTF-8 bytes for duplicate test."},{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/2","status":"success","started_at":"2026-12-29T10:00:03Z","finished_at":"2026-12-29T10:00:04Z","http_status":200,"content":"Synthetic sidecar payload beta with completely different bytes for duplicate test."}]}]}
  match @trajectlint_moon_trace.audit_sidecar_provenance(dup) {
    Ok(r) => {
      assert_eq(r.verdict, @tl.Verdict::Hold)
      let mut saw_ambig = false
      for i = 0; i < r.citation_results.length(); i = i + 1 {
        if r.citation_results[i].status
          is @tl.ProvenanceStatus::Unverifiable(
            @tl.UnverifiableReason::AmbiguousDuplicateCallId,
          ) {
          saw_ambig = true
        }
      }
      assert_true(saw_ambig)
    }
    Err(e) => fail(e)
  }
}
