///|
test "LEAD COUNTEREXAMPLE: turn 2 citing turn 4 call passes legacy GO but strict provenance HOLDs at exact location" {
  // All call IDs exist globally and every turn has strictly valid local timestamps.
  // However, Turn 2 (10:00:04Z) cites call_2 which only completes in Turn 4 (10:00:13Z).
  let future_jsonl =
    #|{"id":"future_case","overall_status":"success","unresolved_items":[],"referenced_call_ids":["call_1","call_2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Compare doc A and doc B."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:04Z","content":"Based on doc B, the result is X.","citations":[{"claim_id":"claim_1","call_ids":["call_2"],"role":"supporting"}],"tool_calls":[{"call_id":"call_1","tool_name":"http_fetch","url":"https://docs.invalid/a","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic document A body with plenty of bytes to pass length validation cleanly."}]},{"turn_index":3,"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"Please also fetch doc B."},{"turn_index":4,"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"Fetched doc B as requested.","citations":[{"claim_id":"claim_2","call_ids":["call_2"],"role":"supporting"}],"tool_calls":[{"call_id":"call_2","tool_name":"http_fetch","url":"https://docs.invalid/b","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic document B body with plenty of bytes to pass length validation cleanly."}]}]}

  // 1. Legacy trajectory-level auditor reproduces GO (100/100)
  match @trajectlint.audit_jsonl(future_jsonl) {
    Ok(legacy) => {
      assert_eq(legacy.verdict, @trajectlint.Verdict::Go)
      assert_eq(legacy.score, 100)
    }
    Err(e) => fail(e)
  }

  // 2. Phase-2 strict provenance MUST HOLD and pinpoint turn[2].citations[1].call[1] + 9000 ms delta
  match
    @trajectlint.audit_provenance_jsonl(
      future_jsonl,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.summary.failed_citations, 1)
      assert_eq(rep.summary.verified_citations, 1)
      let mut saw_future = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        let f = rep.findings[i]
        if f.rule_id == "R08-FUTURE-EVIDENCE" {
          saw_future = true
          assert_eq(f.severity, @trajectlint.Severity::P0Critical)
          assert_eq(f.location, "turn[2].citations[1].call[1]")
          assert_true(f.message.contains("9000 ms"))
        }
      }
      assert_true(saw_future)
      // Zero echo of raw call_id or claim_id
      let out = @trajectlint.render_provenance_markdown(rep) +
        @trajectlint.render_provenance_json(rep)
      assert_true(!out.contains("call_2"))
      assert_true(!out.contains("claim_1"))
      assert_true(!out.contains("future_case"))
    }
    Err(e) => fail(e)
  }
}

///|
test "POSITIVE CONTROL: later assistant turn citing earlier delivered result passes strict provenance GO" {
  let valid_jsonl =
    #|{"id":"valid_cross_turn","overall_status":"success","unresolved_items":[],"referenced_call_ids":["call_1","call_2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Fetch doc A."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:04Z","content":"Got doc A.","citations":[{"claim_id":"c1","call_ids":["call_1"],"role":"supporting"}],"tool_calls":[{"call_id":"call_1","tool_name":"http_fetch","url":"https://docs.invalid/a","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic document A body with plenty of bytes to pass length validation cleanly."}]},{"turn_index":3,"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"Summarize doc A with doc B."},{"turn_index":4,"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"Combined doc A and doc B.","cited_call_ids":["call_1","call_2"],"tool_calls":[{"call_id":"call_2","tool_name":"http_fetch","url":"https://docs.invalid/b","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic document B body with plenty of bytes to pass length validation cleanly."}]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      valid_jsonl,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.p0_count, 0)
      assert_eq(rep.summary.verified_citations, 3)
      assert_eq(rep.summary.unverifiable_citations, 0)
      assert_eq(rep.summary.failed_citations, 0)
      assert_eq(rep.summary.turns_missing_citations, 0)
    }
    Err(e) => fail(e)
  }
}

///|
test "strict mode HOLDs on missing citations and missing async delivered_at; compat mode separates counts" {
  let missing_cit =
    #|{"id":"legacy_no_cit","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Hi"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:03Z","content":"Hello without citations.","tool_calls":[]}]}
  // Compat mode: GO but explicitly reports turns_missing_citations = 1, verified = 0
  match @trajectlint.audit_provenance_jsonl(missing_cit) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.summary.turns_missing_citations, 1)
      assert_eq(rep.summary.verified_citations, 0)
      assert_eq(rep.summary.unverifiable_citations, 0)
    }
    Err(e) => fail(e)
  }
  // Strict mode: P0 HOLD guaranteed
  match
    @trajectlint.audit_provenance_jsonl(
      missing_cit,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.p0_count, 1)
      assert_eq(rep.summary.turns_missing_citations, 1)
    }
    Err(e) => fail(e)
  }

  // Async call without delivered_at -> Unverifiable(MissingDeliveryTimestamp)
  let async_no_deliv =
    #|{"id":"async_missing","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Run job."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Started job.","citations":[{"call_ids":["job_1"]}],"tool_calls":[{"call_id":"job_1","tool_name":"bg_job","url":"https://jobs.invalid/1","status":"success","execution_mode":"async","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic background job output long enough to pass body length checks cleanly."}]}]}
  match @trajectlint.audit_provenance_jsonl(async_no_deliv) {
    Ok(rep) => {
      assert_eq(rep.summary.unverifiable_citations, 1)
      assert_eq(rep.summary.verified_citations, 0)
      assert_eq(rep.summary.turns_missing_citations, 0)
    }
    Err(e) => fail(e)
  }
  match
    @trajectlint.audit_provenance_jsonl(
      async_no_deliv,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 1)
    }
    Err(e) => fail(e)
  }
}

///|
test "async delivery lifecycle and legitimate parallel_group execution" {
  // Valid async: initiated in turn 2 (not cited in turn 2, delivered at 10:00:08Z), cited in turn 4 (10:00:10Z)
  let valid_async =
    #|{"id":"async_ok","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Kick off async task."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:03Z","content":"Initiated task.","citations":[{"call_ids":["ack_1"]}],"tool_calls":[{"call_id":"ack_1","tool_name":"enqueue","url":"https://q.invalid/1","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:02Z","http_status":200,"content":"Synthetic queue acknowledgement document exceeding sixty-four UTF-8 bytes cleanly."},{"call_id":"bg_1","tool_name":"bg_worker","url":"https://jobs.invalid/1","status":"success","execution_mode":"async","started_at":"2026-12-29T10:00:02Z","finished_at":"2026-12-29T10:00:07Z","delivered_at":"2026-12-29T10:00:08Z","http_status":200,"content":"Synthetic async worker result payload exceeding sixty-four UTF-8 bytes cleanly."}]},{"turn_index":3,"role":"user","timestamp":"2026-12-29T10:00:09Z","content":"Show result."},{"turn_index":4,"role":"assistant","timestamp":"2026-12-29T10:00:10Z","content":"Async result ready.","citations":[{"call_ids":["bg_1"]}],"tool_calls":[]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      valid_async,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.summary.verified_citations, 2)
    }
    Err(e) => fail(e)
  }

  // Invalid async lifecycle: delivered_at < finished_at
  let bad_async =
    #|{"id":"async_bad","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Run."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:10Z","content":"Done.","citations":[{"call_ids":["bg_bad"]}],"tool_calls":[{"call_id":"bg_bad","tool_name":"bg_worker","url":"https://jobs.invalid/1","status":"success","execution_mode":"async","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:07Z","delivered_at":"2026-12-29T10:00:05Z","http_status":200,"content":"Synthetic async worker result payload exceeding sixty-four UTF-8 bytes cleanly."}]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      bad_async,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-INVALID-ASYNC-LIFECYCLE" {
          saw = true
        }
      }
      assert_true(saw)
    }
    Err(e) => fail(e)
  }

  // Legitimate parallel_group: overlapping calls in same turn produce no R01-CALL-OVERLAP
  let parallel =
    #|{"id":"par_ok","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Fetch both."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Got both.","citations":[{"call_ids":["p1","p2"]}],"tool_calls":[{"call_id":"p1","tool_name":"http_fetch","url":"https://a.invalid/1","status":"success","parallel_group":"batch-1","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:04Z","http_status":200,"content":"Synthetic parallel document one exceeding sixty-four UTF-8 bytes cleanly for testing."},{"call_id":"p2","tool_name":"http_fetch","url":"https://b.invalid/2","status":"success","parallel_group":"batch-1","started_at":"2026-12-29T10:00:02Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic parallel document two exceeding sixty-four UTF-8 bytes cleanly for testing."}]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      parallel,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.p1_count, 0)
      assert_eq(rep.summary.verified_citations, 2)
    }
    Err(e) => fail(e)
  }
}

///|
test "retry recovery chains, stale refs, cycles, negative evidence, and clock skew tolerance" {
  // 1. Explicit retry_of recovery: citing new call is Verified; citing old failed call is R08-STALE-FAILED-REF
  let retry_ok =
    #|{"id":"r_ok","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Fetch."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:08Z","content":"Recovered.","citations":[{"call_ids":["c2"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://a.invalid/doc","status":"failed","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:02Z","http_status":503,"content":"","error_snippet":"503 Temporary"},{"call_id":"c2","tool_name":"http_fetch","url":"https://a.invalid/doc","retry_of":"c1","status":"success","started_at":"2026-12-29T10:00:03Z","finished_at":"2026-12-29T10:00:06Z","http_status":200,"content":"Synthetic recovered document body exceeding sixty-four UTF-8 bytes cleanly for retry testing."}]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      retry_ok,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.summary.verified_citations, 1)
    }
    Err(e) => fail(e)
  }

  let stale_ref =
    #|{"id":"r_stale","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Fetch."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:08Z","content":"Stale.","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://a.invalid/doc","status":"failed","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:02Z","http_status":503,"content":"","error_snippet":"503 Temporary"},{"call_id":"c2","tool_name":"http_fetch","url":"https://a.invalid/doc","retry_of":"c1","status":"success","started_at":"2026-12-29T10:00:03Z","finished_at":"2026-12-29T10:00:06Z","http_status":200,"content":"Synthetic recovered document body exceeding sixty-four UTF-8 bytes cleanly for retry testing."}]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      stale_ref,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      let mut saw_stale = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-STALE-FAILED-REF" {
          saw_stale = true
        }
      }
      assert_true(saw_stale)
    }
    Err(e) => fail(e)
  }

  // 2. retry_of cycle triggers R08-RETRY-CYCLE (P0 HOLD)
  let cycle =
    #|{"id":"r_cyc","overall_status":"partial","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Fetch."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:08Z","content":"Loop.","citations":[{"call_ids":["c1"],"role":"negative_evidence"}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://a.invalid/doc","retry_of":"c2","status":"failed","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:02Z","http_status":503,"content":"","error_snippet":"503"},{"call_id":"c2","tool_name":"http_fetch","url":"https://a.invalid/doc","retry_of":"c1","status":"failed","started_at":"2026-12-29T10:00:03Z","finished_at":"2026-12-29T10:00:04Z","http_status":503,"content":"","error_snippet":"503"}]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      cycle,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw_cyc = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-RETRY-CYCLE" {
          saw_cyc = true
        }
      }
      assert_true(saw_cyc)
    }
    Err(e) => fail(e)
  }

  // 3. NegativeEvidence citing 404 is Verified
  let neg =
    #|{"id":"neg_ok","overall_status":"partial","unresolved_items":["https://a.invalid/404"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Check."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Returned 404.","citations":[{"call_ids":["nf_1"],"role":"negative_evidence"}],"tool_calls":[{"call_id":"nf_1","tool_name":"http_fetch","url":"https://a.invalid/404","status":"failed","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:02Z","http_status":404,"content":"","error_snippet":"404 Not Found"}]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      neg,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.summary.verified_citations, 1)
    }
    Err(e) => fail(e)
  }

  // 4. Clock skew: 50ms within 100ms tolerance emits P2 (GO); 150ms exceeds tolerance (HOLD)
  let skew_in =
    #|{"id":"skew_ok","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00.000Z","content":"Check."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:02.000Z","content":"Done.","citations":[{"call_ids":["sk_1"]}],"tool_calls":[{"call_id":"sk_1","tool_name":"http_fetch","url":"https://a.invalid/s","status":"success","started_at":"2026-12-29T10:00:01.000Z","finished_at":"2026-12-29T10:00:02.050Z","http_status":200,"content":"Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for skew boundary testing."}]}]}
  let skew_cfg : @trajectlint.ProvenanceConfig = {
    ..@trajectlint.ProvenanceConfig::strict(),
    max_clock_skew_ms: 100L,
  }
  match @trajectlint.audit_provenance_jsonl(skew_in, config=skew_cfg) {
    Ok(rep) => {
      assert_eq(rep.summary.clock_skew_tolerated_count, 1)
      let mut saw_skew = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-CLOCK-SKEW-TOLERATED" {
          saw_skew = true
        }
      }
      assert_true(saw_skew)
    }
    Err(e) => fail(e)
  }
  let skew_over =
    #|{"id":"skew_bad","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00.000Z","content":"Check."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:02.000Z","content":"Done.","citations":[{"call_ids":["sk_2"]}],"tool_calls":[{"call_id":"sk_2","tool_name":"http_fetch","url":"https://a.invalid/s","status":"success","started_at":"2026-12-29T10:00:01.000Z","finished_at":"2026-12-29T10:00:02.150Z","http_status":200,"content":"Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for skew boundary testing."}]}]}
  match @trajectlint.audit_provenance_jsonl(skew_over, config=skew_cfg) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.summary.failed_citations, 1)
    }
    Err(e) => fail(e)
  }
}

///|
test "provenance report preserves zero-echo privacy invariant and uncertain-boundary HOLD" {
  let raw =
    #|{"id":"SENTINEL_TRAJ","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"{\"api_key\":{\"open\":\"SENTINEL_SECRET\"","citations":[{"claim_id":"SENTINEL_CLAIM","call_ids":["SENTINEL_ORPHAN"]}],"tool_calls":[]}]}
  match
    @trajectlint.audit_provenance_jsonl(
      raw,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let out = @trajectlint.render_provenance_markdown(rep) +
        @trajectlint.render_provenance_json(rep)
      for
        tok in [
          "SENTINEL_TRAJ", "SENTINEL_SECRET", "SENTINEL_CLAIM", "SENTINEL_ORPHAN",
        ] {
        assert_true(!out.contains(tok))
      }
      let mut saw_uncertain = false
      let mut saw_orphan = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R06-UNCERTAIN-BOUNDARY" {
          saw_uncertain = true
        }
        if rep.findings[i].rule_id == "R08-ORPHAN-ANSWER-REF" {
          saw_orphan = true
        }
      }
      assert_true(saw_uncertain)
      assert_true(saw_orphan)
    }
    Err(e) => fail(e)
  }
}

///|
test "review-e77b927: delivery time contradictions block while legitimate boundaries pass" {
  let strict = @trajectlint.ProvenanceConfig::strict()
  // 1. sync + delivered_at after answer -> HOLD (R08-INVALID-ASYNC-LIFECYCLE + R08-FUTURE-EVIDENCE)
  let sync_late =
    #|{"id":"sync_late","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Read"},{"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Ans","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","execution_mode":"sync","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","delivered_at":"2026-12-29T10:00:06Z","http_status":200,"content":"Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for delivery testing."}]}]}
  match @trajectlint.audit_provenance_jsonl(sync_late, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw_life = false
      let mut saw_future = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-INVALID-ASYNC-LIFECYCLE" {
          saw_life = true
        }
        if rep.findings[i].rule_id == "R08-FUTURE-EVIDENCE" {
          saw_future = true
        }
      }
      assert_true(saw_life)
      assert_true(saw_future)
    }
    Err(e) => fail(e)
  }

  // 2. Omitted execution_mode + delivered_at after answer -> HOLD (R08-FUTURE-EVIDENCE)
  let implicit_late =
    #|{"id":"impl_late","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Read"},{"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Ans","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","delivered_at":"2026-12-29T10:00:06Z","http_status":200,"content":"Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for delivery testing."}]}]}
  match @trajectlint.audit_provenance_jsonl(implicit_late, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw_future = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-FUTURE-EVIDENCE" {
          saw_future = true
        }
      }
      assert_true(saw_future)
    }
    Err(e) => fail(e)
  }

  // 3. Invalid delivered_at with sync or omitted execution_mode -> HOLD (R08-INVALID-ASYNC-LIFECYCLE)
  for mode_field in ["\"execution_mode\":\"sync\",", ""] {
    let bad_deliv = "{\"id\":\"bad_d\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"Ans\",\"citations\":[{\"call_ids\":[\"c1\"]}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/1\",\"status\":\"success\"," +
      mode_field +
      "\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"delivered_at\":\"bad\",\"http_status\":200,\"content\":\"Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for delivery testing.\"}]}]}"
    match @trajectlint.audit_provenance_jsonl(bad_deliv, config=strict) {
      Ok(rep) => {
        assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
        let mut saw_life = false
        for i = 0; i < rep.findings.length(); i = i + 1 {
          if rep.findings[i].rule_id == "R08-INVALID-ASYNC-LIFECYCLE" {
            saw_life = true
          }
        }
        assert_true(saw_life)
      }
      Err(e) => fail(e)
    }
  }

  // 4. Legitimate delivery boundaries MUST pass GO
  let legits : Array[String] = [
    "\"delivered_at\":\"2026-12-29T10:00:03Z\",", "\"delivered_at\":\"2026-12-29T10:00:04Z\",",
    "\"delivered_at\":\"2026-12-29T10:00:05Z\",", "\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-29T10:00:03Z\",",
    "\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-29T10:00:05Z\",", "",
  ]
  for extra in legits {
    let ok_json = "{\"id\":\"ok_d\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"Ans\",\"citations\":[{\"call_ids\":[\"c1\"]}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/1\",\"status\":\"success\"," +
      extra +
      "\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"http_status\":200,\"content\":\"Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for delivery testing.\"}]}]}"
    match @trajectlint.audit_provenance_jsonl(ok_json, config=strict) {
      Ok(rep) => {
        assert_eq(rep.verdict, @trajectlint.Verdict::Go)
        assert_eq(rep.summary.verified_citations, 1)
      }
      Err(e) => fail(e)
    }
  }
}

///|
test "review-e77b927: strict task-level recovery checks tool, url, order, and delivery time" {
  let strict = @trajectlint.ProvenanceConfig::strict()
  let compat = @trajectlint.ProvenanceConfig::default()
  let body = "Synthetic recovered document body exceeding sixty-four UTF-8 bytes cleanly for testing."

  let mk = fn(
    retry_url : String,
    retry_tool : String,
    retry_extra : String,
    t2_cit : String,
  ) -> String {
    "{\"id\":\"rec\",\"overall_status\":\"success\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"Failed once\",\"citations\":[{\"call_ids\":[\"c1\"],\"role\":\"negative_evidence\"}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/1\",\"status\":\"failed\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"http_status\":503,\"content\":\"\",\"error_snippet\":\"503 upstream\"}]},{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:10Z\",\"content\":\"Retry\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:15Z\",\"content\":\"Done\",\"citations\":[{\"call_ids\":[\"" +
    t2_cit +
    "\"],\"role\":\"" +
    (if t2_cit == "c1" { "negative_evidence" } else { "supporting" }) +
    "\"}],\"tool_calls\":[{\"call_id\":\"c2\",\"tool_name\":\"" +
    retry_tool +
    "\",\"url\":\"" +
    retry_url +
    "\",\"status\":\"success\"," +
    retry_extra +
    "\"started_at\":\"2026-12-29T10:00:11Z\",\"finished_at\":\"2026-12-29T10:00:13Z\",\"http_status\":200,\"content\":\"" +
    body +
    "\"}]}]}"
  }

  // Control: same tool, same URL, ordered -> strict GO
  match
    @trajectlint.audit_provenance_jsonl(
      mk("https://docs.invalid/1", "http_fetch", "", "c2"),
      config=strict,
    ) {
    Ok(rep) => assert_eq(rep.verdict, @trajectlint.Verdict::Go)
    Err(e) => fail(e)
  }

  // Different URL -> strict HOLD (P0 R05-STATUS-CONFLICT); compat keeps P1Warning
  let other_url = mk("https://docs.invalid/1other", "http_fetch", "", "c2")
  match @trajectlint.audit_provenance_jsonl(other_url, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw_p0 = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R05-STATUS-CONFLICT" &&
          rep.findings[i].severity is @trajectlint.Severity::P0Critical {
          saw_p0 = true
        }
      }
      assert_true(saw_p0)
    }
    Err(e) => fail(e)
  }
  match @trajectlint.audit_provenance_jsonl(other_url, config=compat) {
    Ok(rep) => {
      let mut saw_p1 = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R05-STATUS-CONFLICT" &&
          rep.findings[i].severity is @trajectlint.Severity::P1Warning {
          saw_p1 = true
        }
      }
      assert_true(saw_p1)
    }
    Err(e) => fail(e)
  }

  // Different tool, undelivered async retry, future-delivered async retry -> all strict HOLD
  for
    case_json in [
      mk("https://docs.invalid/1", "count_chars", "", "c2"),
      mk(
        "https://docs.invalid/1", "http_fetch", "\"execution_mode\":\"async\",",
        "c1",
      ),
      mk(
        "https://docs.invalid/1", "http_fetch", "\"execution_mode\":\"async\",\"delivered_at\":\"2026-12-29T10:00:21Z\",",
        "c1",
      ),
    ] {
    match @trajectlint.audit_provenance_jsonl(case_json, config=strict) {
      Ok(rep) => {
        assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
        let mut saw_r05 = false
        for i = 0; i < rep.findings.length(); i = i + 1 {
          if rep.findings[i].rule_id == "R05-STATUS-CONFLICT" &&
            rep.findings[i].severity is @trajectlint.Severity::P0Critical {
            saw_r05 = true
          }
        }
        assert_true(saw_r05)
      }
      Err(e) => fail(e)
    }
  }

  // Explicit cross-target retry_of -> R08-RETRY-TARGET-MISMATCH (strict HOLD)
  let mismatch =
    #|{"id":"mm","overall_status":"success","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Read"},{"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"A","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic document one exceeding sixty-four UTF-8 bytes cleanly for retry mismatch testing."}]},{"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"Read B"},{"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"B","citations":[{"call_ids":["c2"]}],"tool_calls":[{"call_id":"c2","tool_name":"http_fetch","url":"https://docs.invalid/2","retry_of":"c1","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic document two exceeding sixty-four UTF-8 bytes cleanly for retry mismatch testing."}]}]}
  match @trajectlint.audit_provenance_jsonl(mismatch, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw_mm = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-RETRY-TARGET-MISMATCH" {
          saw_mm = true
        }
      }
      assert_true(saw_mm)
    }
    Err(e) => fail(e)
  }
}

///|
test "review-e77b927: no-answer not_applicable, duplicate-id ambiguity, distinct retry codes" {
  let strict = @trajectlint.ProvenanceConfig::strict()
  let compat = @trajectlint.ProvenanceConfig::default()

  // 1. no-answer: user-only trajectory marks not_applicable=true; strict HOLD, compat P2
  let no_ans =
    #|{"id":"no_ans","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Hello"}]}
  match @trajectlint.audit_provenance_jsonl(no_ans, config=strict) {
    Ok(rep) => {
      assert_true(rep.summary.not_applicable)
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 1)
    }
    Err(e) => fail(e)
  }
  match @trajectlint.audit_provenance_jsonl(no_ans, config=compat) {
    Ok(rep) => {
      assert_true(rep.summary.not_applicable)
      assert_eq(rep.p0_count, 0)
    }
    Err(e) => fail(e)
  }

  // 2. duplicate-id: references to duplicated call_id are NOT counted as verified
  let dup_id =
    #|{"id":"dup_ref","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"A"},{"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"A","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic document one exceeding sixty-four UTF-8 bytes cleanly for duplicate ID test."}]},{"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"B"},{"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"B","citations":[{"call_ids":["c2"]}],"tool_calls":[{"call_id":"c2","tool_name":"http_fetch","url":"https://docs.invalid/2","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic document two exceeding sixty-four UTF-8 bytes cleanly for duplicate ID test."}]},{"role":"user","timestamp":"2026-12-29T10:00:20Z","content":"C"},{"role":"assistant","timestamp":"2026-12-29T10:00:25Z","content":"C","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/3","status":"success","started_at":"2026-12-29T10:00:21Z","finished_at":"2026-12-29T10:00:23Z","http_status":200,"content":"Synthetic document three exceeding sixty-four UTF-8 bytes cleanly for duplicate ID test."}]}]}
  match @trajectlint.audit_provenance_jsonl(dup_id, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.summary.verified_citations, 1)
      assert_eq(rep.summary.unverifiable_citations, 2)
    }
    Err(e) => fail(e)
  }

  // 3. Distinct retry error codes: unknown target -> R08-ORPHAN-RETRY-REF; out-of-order -> R08-RETRY-ORDER
  let orphan_retry =
    #|{"id":"or","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"A"},{"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"A","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","retry_of":"missing","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for orphan retry testing."}]}]}
  match @trajectlint.audit_provenance_jsonl(orphan_retry, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-ORPHAN-RETRY-REF" {
          saw = true
        }
      }
      assert_true(saw)
    }
    Err(e) => fail(e)
  }

  let future_retry =
    #|{"id":"fr","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"A"},{"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"A","citations":[{"call_ids":["c1"]}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://docs.invalid/1","retry_of":"c2","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic document one exceeding sixty-four UTF-8 bytes cleanly for future retry testing."}]},{"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"B"},{"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"B","citations":[{"call_ids":["c2"]}],"tool_calls":[{"call_id":"c2","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic document two exceeding sixty-four UTF-8 bytes cleanly for future retry testing."}]}]}
  match @trajectlint.audit_provenance_jsonl(future_retry, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-RETRY-ORDER" {
          saw = true
        }
      }
      assert_true(saw)
    }
    Err(e) => fail(e)
  }
}

///|
test "review-28dfc2e: explicit-sync-equal counts invalid lifecycle citation as failed, not verified" {
  let strict = @trajectlint.ProvenanceConfig::strict()
  let raw =
    #|{"id":"sync_eq","turns":[{"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Read"},{"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"A","citations":[{"call_ids":["call_1"]}],"tool_calls":[{"call_id":"call_1","tool_name":"http_fetch","url":"https://docs.invalid/1","status":"success","execution_mode":"sync","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","delivered_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic document one exceeding sixty-four UTF-8 bytes cleanly for lifecycle accounting test."}]},{"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"Read B"},{"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"B","citations":[{"call_ids":["call_2"]}],"tool_calls":[{"call_id":"call_2","tool_name":"http_fetch","url":"https://docs.invalid/2","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic document two exceeding sixty-four UTF-8 bytes cleanly for lifecycle accounting test."}]}]}
  match @trajectlint.audit_provenance_jsonl(raw, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.summary.total_citations, 2)
      assert_eq(rep.summary.verified_citations, 1)
      assert_eq(rep.summary.unverifiable_citations, 0)
      assert_eq(rep.summary.failed_citations, 1)
      assert_eq(
        rep.summary.verified_citations +
        rep.summary.unverifiable_citations +
        rep.summary.failed_citations,
        rep.summary.total_citations,
      )
      let mut saw_life = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-INVALID-ASYNC-LIFECYCLE" {
          saw_life = true
        }
      }
      assert_true(saw_life)
    }
    Err(e) => fail(e)
  }
}

///|
test "review-28dfc2e: timezone offset equality, 1ms late, self cycle, and batch isolation" {
  let strict = @trajectlint.ProvenanceConfig::strict()
  let body = "Synthetic document body exceeding sixty-four UTF-8 bytes cleanly for boundary testing."

  // offset-equal (+08:00 equivalent to Z) -> GO, verified=2
  let offset_eq = "{\"id\":\"off\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"A\",\"citations\":[{\"call_ids\":[\"c1\"]}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/1\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"delivered_at\":\"2026-12-29T18:00:05+08:00\",\"http_status\":200,\"content\":\"" +
    body +
    "\"}]},{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:10Z\",\"content\":\"Read B\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:15Z\",\"content\":\"B\",\"citations\":[{\"call_ids\":[\"c2\"]}],\"tool_calls\":[{\"call_id\":\"c2\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/2\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:11Z\",\"finished_at\":\"2026-12-29T10:00:13Z\",\"http_status\":200,\"content\":\"" +
    body +
    "2\"}]}]}"
  match @trajectlint.audit_provenance_jsonl(offset_eq, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.summary.verified_citations, 2)
      assert_eq(rep.summary.failed_citations, 0)
    }
    Err(e) => fail(e)
  }

  // one-ms-late -> HOLD, verified=1, failed=1
  let one_ms = "{\"id\":\"1ms\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"A\",\"citations\":[{\"call_ids\":[\"c1\"]}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/1\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"delivered_at\":\"2026-12-29T10:00:05.001Z\",\"http_status\":200,\"content\":\"" +
    body +
    "\"}]},{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:10Z\",\"content\":\"Read B\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:15Z\",\"content\":\"B\",\"citations\":[{\"call_ids\":[\"c2\"]}],\"tool_calls\":[{\"call_id\":\"c2\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/2\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:11Z\",\"finished_at\":\"2026-12-29T10:00:13Z\",\"http_status\":200,\"content\":\"" +
    body +
    "2\"}]}]}"
  match @trajectlint.audit_provenance_jsonl(one_ms, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.summary.verified_citations, 1)
      assert_eq(rep.summary.failed_citations, 1)
    }
    Err(e) => fail(e)
  }

  // cycle-self -> HOLD (R08-RETRY-CYCLE)
  let self_cyc = "{\"id\":\"sc\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"A\",\"citations\":[{\"call_ids\":[\"c1\"]}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/1\",\"retry_of\":\"c1\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"http_status\":200,\"content\":\"" +
    body +
    "\"}]}]}"
  match @trajectlint.audit_provenance_jsonl(self_cyc, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw_cyc = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R08-RETRY-CYCLE" {
          saw_cyc = true
        }
      }
      assert_true(saw_cyc)
    }
    Err(e) => fail(e)
  }

  // batch-missing -> HOLD; batch-isolated -> GO, verified=2
  let t1 = "{\"id\":\"b1\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"A\",\"citations\":[{\"call_ids\":[\"bc1\"]}],\"tool_calls\":[{\"call_id\":\"bc1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/1\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"http_status\":200,\"content\":\"" +
    body +
    "\"}]}]}"
  let t2_missing = "{\"id\":\"b2\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"}]}"
  let t2_ok = "{\"id\":\"b2\",\"turns\":[{\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Read\"},{\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:05Z\",\"content\":\"A\",\"citations\":[{\"call_ids\":[\"bc2\"]}],\"tool_calls\":[{\"call_id\":\"bc2\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/2\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"http_status\":200,\"content\":\"" +
    body +
    "2\"}]}]}"
  match
    @trajectlint.audit_provenance_jsonl(t1 + "\n" + t2_missing, config=strict) {
    Ok(rep) => assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
    Err(e) => fail(e)
  }
  match @trajectlint.audit_provenance_jsonl(t1 + "\n" + t2_ok, config=strict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.summary.verified_citations, 2)
    }
    Err(e) => fail(e)
  }
}

///|
test "minimal new-API provenance consumer covers Unspecified, AmbiguousDuplicateCallId, and not_applicable" {
  fn describe_mode(m : @trajectlint.CallExecutionMode) -> String {
    match m {
      Sync => "sync"
      Async => "async"
      Unspecified => "unspecified"
    }
  }
  fn is_dup_reason(r : @trajectlint.UnverifiableReason) -> Bool {
    match r {
      AmbiguousDuplicateCallId => true
      MissingAnswerCitations
      | MissingAnswerTimestamp
      | MissingCallTimestamp
      | MissingDeliveryTimestamp
      | AmbiguousRetryTarget
      | UnscopedLegacyRef => false
    }
  }
  assert_eq(describe_mode(Sync), "sync")
  assert_eq(describe_mode(Async), "async")
  assert_eq(describe_mode(Unspecified), "unspecified")
  assert_true(is_dup_reason(AmbiguousDuplicateCallId))
  assert_false(is_dup_reason(MissingAnswerCitations))

  let s : @trajectlint.AnswerProvenanceSummary = {
    total_assistant_turns: 0,
    turns_with_citations: 0,
    turns_missing_citations: 0,
    total_citations: 0,
    verified_citations: 0,
    unverifiable_citations: 0,
    failed_citations: 0,
    clock_skew_tolerated_count: 0,
    not_applicable: true,
  }
  assert_true(s.not_applicable)
}
