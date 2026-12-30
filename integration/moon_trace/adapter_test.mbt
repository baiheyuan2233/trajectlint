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
fn has_paired_rule(
  rep : @trajectlint_moon_trace.PairedAuditReport,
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
test "scoped IDs allow cross-trace span_1/span_2 reuse with verified bijective reverse mapping" {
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
      assert_eq(rep.scoped_mapping.unique_scoped_ids, 4)
      assert_eq(rep.scoped_mapping.scoped_id_collisions, 0)
      assert_eq(rep.scoped_mapping.cross_trace_local_id_reuses, 2)
      assert_eq(rep.scoped_mapping.within_trace_dup_span_ids, 0)
      assert_eq(rep.scoped_mapping.dup_trace_ids, 0)
      assert_eq(rep.scoped_mapping.reverse_mapping_verified, true)
      assert_eq(rep.structure_verdict, "GO")
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_eq(rep.action, "read_only_audit")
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
test "clean control stays GO/GO/publishable=true while all 11 fc266b7 holes HOLD/publishable=false" {
  let clean =
    #|{"id":"t_clean","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_clean","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{"source":"synthetic","description":"api_key guidance"},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(clean) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "GO")
      assert_eq(rep.privacy_verdict, "GO")
      assert_eq(rep.publishable, true)
    }
    Err(e) => fail(e)
  }

  // Empty / whitespace input
  match @trajectlint_moon_trace.audit_moon_trace_jsonl("   \n  ") {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-EMPTY-DATASET"))
    }
    Err(e) => fail(e)
  }

  // metadata key-value secret (case variants, escaped key, empty/placeholder allowed)
  let meta_kv =
    #|{"id":"t_mkv","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_mkv","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{"api_key":"SyntheticMarker_636_001"},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(meta_kv) {
    Ok(rep) => {
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "R06-SECRET"))
      let js = @trajectlint_moon_trace.render_batch_report_json(rep)
      assert_true(!js.contains("SyntheticMarker_636_001"))
      assert_true(!js.contains("api_key"))
    }
    Err(e) => fail(e)
  }

  let meta_upper =
    #|{"id":"t_mup","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_mup","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{"API_KEY":"UpperSecret99"},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(meta_upper) {
    Ok(rep) => {
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "R06-SECRET"))
    }
    Err(e) => fail(e)
  }

  let meta_placeholder =
    #|{"id":"t_mpl","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_mpl","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{"api_key":"","token":"<YOUR_API_KEY>"},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(meta_placeholder) {
    Ok(rep) => {
      assert_eq(rep.privacy_verdict, "GO")
      assert_eq(rep.publishable, true)
    }
    Err(e) => fail(e)
  }

  // Extension field with email
  let ext =
    #|{"id":"t_ext","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_ext","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[],"custom_text":"fixture@audit.invalid"}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(ext) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(rep.unknown_extension_fields == 1)
      assert_true(has_rule(rep, "MT-UNKNOWN-EXTENSION-FIELD"))
      assert_true(has_rule(rep, "R06-PII-EMAIL"))
      assert_true(
        !@trajectlint_moon_trace.render_batch_report_json(rep).contains(
          "fixture@audit.invalid",
        ),
      )
    }
    Err(e) => fail(e)
  }

  // Malformed events & error_message & invalid status & missing start & multi-root & repeat trace
  let malformed_ev =
    #|{"id":"t_mev","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_mev","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":["fixture@audit.invalid"]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(malformed_ev) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-MALFORMED-EVENTS"))
      assert_true(has_rule(rep, "R06-PII-EMAIL"))
    }
    Err(e) => fail(e)
  }

  let malformed_err =
    #|{"id":"t_merr","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_merr","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":{"message":"fixture@audit.invalid"},"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(malformed_err) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-MALFORMED-ERROR-MESSAGE"))
      assert_true(has_rule(rep, "R06-PII-EMAIL"))
    }
    Err(e) => fail(e)
  }

  let bad_status =
    #|{"id":"t_st","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_st","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Unknown","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(bad_status) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-INVALID-STATUS"))
    }
    Err(e) => fail(e)
  }

  let no_start =
    #|{"id":"t_ns","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_ns","name":"agent.run","end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(no_start) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-MISSING-START"))
    }
    Err(e) => fail(e)
  }

  let multi_root =
    #|{"id":"t_mr","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_mr","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]},"s2":{"id":"s2","parent_id":null,"trace_id":"t_mr","name":"tool.a","start_time_ms":105,"end_time_ms":110,"duration_ms":5,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(multi_root) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.multi_root_spans, 1)
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-MULTIPLE-ROOTS"))
    }
    Err(e) => fail(e)
  }

  let repeat_trace =
    #|{"id":"t_dup","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_dup","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
    #|{"id":"t_dup","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t_dup","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(repeat_trace) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.scoped_mapping.dup_trace_ids, 1)
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-DUP-TRACE-ID"))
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
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-MISSING-PARENT"))
    }
    Err(e) => fail(e)
  }

  let cycle =
    #|{"id":"t2","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":"s2","trace_id":"t2","name":"agent.run","start_time_ms":100,"end_time_ms":120,"duration_ms":20,"input":"","output":"","status":"Ok","error_message":null,"metadata":{},"events":[]},"s2":{"id":"s2","parent_id":"s1","trace_id":"t2","name":"tool.a","start_time_ms":105,"end_time_ms":110,"duration_ms":5,"input":"","output":"","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(cycle) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-PARENT-CYCLE"))
    }
    Err(e) => fail(e)
  }

  let skew_run_skip =
    #|{"id":"t3","root_span_id":"s1","start_time_ms":100,"end_time_ms":120,"spans":{"s1":{"id":"s1","parent_id":null,"trace_id":"t3","name":"agent.run","start_time_ms":120,"end_time_ms":110,"duration_ms":0,"input":"","output":"","status":"Running","error_message":null,"metadata":{},"events":[]},"s2":{"id":"s2","parent_id":"s1","trace_id":"t3","name":"other","start_time_ms":105,"end_time_ms":null,"duration_ms":null,"input":"","output":"","status":"Skipped","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_jsonl(skew_run_skip) {
    Ok(rep) => {
      assert_eq(rep.structure_verdict, "HOLD")
      assert_eq(rep.publishable, false)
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
      assert_eq(rep.publishable, false)
      assert_true(has_rule(rep, "MT-DUP-SPAN-KEY"))
    }
    Err(e) => fail(e)
  }
}

///|
test "real Trace+Sidecar pairing catches wrong trace, altered time, missing span, cross-trace bleed, and duplicate IDs" {
  let sidecar =
    #|{"trace_id":"trace_pair_1","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Run"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Done","citations":[{"claim_id":"k1","span_ids":["span_2"],"role":"supporting"}]}],"span_bindings":[{"span_id":"span_2","expected_tool_name":"tool.fetch","expected_end_time_ms":1798538403000}]}

  // (a) Valid matching trace -> GO
  let good =
    #|{"id":"trace_pair_1","root_span_id":"span_1","start_time_ms":1798538400000,"end_time_ms":1798538404000,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_pair_1","name":"agent.run","start_time_ms":1798538400000,"end_time_ms":1798538404000,"duration_ms":4000,"input":"q","output":"a","status":"Ok","error_message":null,"metadata":{},"events":[]},"span_2":{"id":"span_2","parent_id":"span_1","trace_id":"trace_pair_1","name":"tool.fetch","start_time_ms":1798538401000,"end_time_ms":1798538403000,"duration_ms":2000,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match @trajectlint_moon_trace.audit_moon_trace_with_sidecar(good, sidecar) {
    Ok(r) => {
      assert_eq(r.verdict, "GO")
      assert_eq(r.verified_citations, 1)
      assert_eq(r.failed_citations, 0)
    }
    Err(e) => fail(e)
  }

  // Intrinsic span times are integer ms. Sidecar delivery can be much finer.
  let late = sidecar.replace_all(
    old="1798538403000}",
    new="1798538403000,\"delivered_at\":\"2026-12-29T10:00:05.000000001Z\"}",
  )
  match @trajectlint_moon_trace.audit_moon_trace_with_sidecar(good, late) {
    Ok(r) => {
      assert_eq(r.verdict, "HOLD")
      assert_true(has_paired_rule(r, "R08-FUTURE-EVIDENCE"))
      assert_eq(r.verified_citations, 0)
    }
    Err(e) => fail(e)
  }

  // (b) Wrong trace -> HOLD PAIRED-TRACE-MISMATCH
  let wrong_trace =
    #|{"id":"trace_other","root_span_id":"span_1","start_time_ms":1798538400000,"end_time_ms":1798538404000,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_other","name":"agent.run","start_time_ms":1798538400000,"end_time_ms":1798538404000,"duration_ms":4000,"input":"q","output":"a","status":"Ok","error_message":null,"metadata":{},"events":[]},"span_2":{"id":"span_2","parent_id":"span_1","trace_id":"trace_other","name":"tool.fetch","start_time_ms":1798538401000,"end_time_ms":1798538403000,"duration_ms":2000,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match
    @trajectlint_moon_trace.audit_moon_trace_with_sidecar(wrong_trace, sidecar) {
    Ok(r) => {
      assert_eq(r.verdict, "HOLD")
      assert_eq(r.verified_citations, 0)
      assert_true(has_paired_rule(r, "PAIRED-TRACE-MISMATCH"))
    }
    Err(e) => fail(e)
  }

  // (c) Altered time (future relative to assistant 10:00:05Z = 1798538405000) -> HOLD TIME-MISMATCH + R08-FUTURE-EVIDENCE
  let shifted =
    #|{"id":"trace_pair_1","root_span_id":"span_1","start_time_ms":1798538400000,"end_time_ms":1798538408000,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_pair_1","name":"agent.run","start_time_ms":1798538400000,"end_time_ms":1798538408000,"duration_ms":8000,"input":"q","output":"a","status":"Ok","error_message":null,"metadata":{},"events":[]},"span_2":{"id":"span_2","parent_id":"span_1","trace_id":"trace_pair_1","name":"tool.fetch","start_time_ms":1798538406000,"end_time_ms":1798538407000,"duration_ms":1000,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match
    @trajectlint_moon_trace.audit_moon_trace_with_sidecar(shifted, sidecar) {
    Ok(r) => {
      assert_eq(r.verdict, "HOLD")
      assert_eq(r.verified_citations, 0)
      assert_true(has_paired_rule(r, "PAIRED-TIME-MISMATCH"))
      assert_true(has_paired_rule(r, "R08-FUTURE-EVIDENCE"))
    }
    Err(e) => fail(e)
  }

  // (d) & (e) Missing span_2 in bound trace even though another trace has span_2 -> HOLD PAIRED-MISSING-SPAN (no bleed!)
  let no_bleed =
    #|{"id":"trace_pair_1","root_span_id":"span_1","start_time_ms":1798538400000,"end_time_ms":1798538404000,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_pair_1","name":"agent.run","start_time_ms":1798538400000,"end_time_ms":1798538404000,"duration_ms":4000,"input":"q","output":"a","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
    #|{"id":"trace_other","root_span_id":"span_1","start_time_ms":1798538400000,"end_time_ms":1798538404000,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_other","name":"agent.run","start_time_ms":1798538400000,"end_time_ms":1798538404000,"duration_ms":4000,"input":"q","output":"a","status":"Ok","error_message":null,"metadata":{},"events":[]},"span_2":{"id":"span_2","parent_id":"span_1","trace_id":"trace_other","name":"tool.fetch","start_time_ms":1798538401000,"end_time_ms":1798538403000,"duration_ms":2000,"input":"clean","output":"ok","status":"Ok","error_message":null,"metadata":{},"events":[]}}}
  match
    @trajectlint_moon_trace.audit_moon_trace_with_sidecar(no_bleed, sidecar) {
    Ok(r) => {
      assert_eq(r.verdict, "HOLD")
      assert_eq(r.verified_citations, 0)
      assert_true(has_paired_rule(r, "PAIRED-MISSING-SPAN"))
    }
    Err(e) => fail(e)
  }

  // (f) Duplicate trace_id -> HOLD PAIRED-DUP-TRACE-ID
  let dup_trace = good + "\n" + good
  match
    @trajectlint_moon_trace.audit_moon_trace_with_sidecar(dup_trace, sidecar) {
    Ok(r) => {
      assert_eq(r.verdict, "HOLD")
      assert_eq(r.verified_citations, 0)
      assert_true(has_paired_rule(r, "PAIRED-DUP-TRACE-ID"))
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
