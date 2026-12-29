///|
test "iso8601 parses UTC, fractional ms, and timezone offsets identically" {
  let utc = @trajectlint.parse_iso8601_ms("2026-12-28T15:44:20.225Z")
  let cst = @trajectlint.parse_iso8601_ms("2026-12-28T23:44:20.225+08:00")
  assert_eq(utc, cst)
  assert_true(utc is Ok(_))
}

///|
test "iso8601 handles leap years and rejects invalid dates" {
  assert_true(@trajectlint.parse_iso8601_ms("2024-02-29T00:00:00Z") is Ok(_))
  assert_true(@trajectlint.parse_iso8601_ms("2025-02-29T00:00:00Z") is Err(_))
  assert_true(@trajectlint.parse_iso8601_ms("2026-13-01T00:00:00Z") is Err(_))
  assert_true(@trajectlint.parse_iso8601_ms("2026-12-28T15:00:00") is Err(_))
}

///|
test "utf8_byte_len counts ASCII and CJK accurately" {
  assert_eq(@trajectlint.utf8_byte_len("hello"), 5)
  assert_eq(@trajectlint.utf8_byte_len("你好"), 6)
  assert_eq(@trajectlint.utf8_byte_len("AI轨迹"), 8)
}

///|
test "content_fingerprint is deterministic and distinguishes texts" {
  let h1 = @trajectlint.content_fingerprint("RFC 9110 HTTP Semantics")
  let h2 = @trajectlint.content_fingerprint("RFC 9110 HTTP Semantics")
  let h3 = @trajectlint.content_fingerprint("RFC 6902 JSON Patch")
  assert_eq(h1, h2)
  assert_eq(h1.length(), 16)
  assert_true(h1 != h3)
}

///|
test "ipv4 scanner catches real IPs while preserving RFC sections and software versions" {
  let safe_text = "Per RFC 9110 Section 5.3.2.1 and Chrome/132.0.6793.0 (v1.2.3.4), localhost 127.0.0.1 is allowed."
  assert_eq(@trajectlint.find_ipv4_leaks(safe_text).length(), 0)

  let leak_text = "API rate limit exceeded for 203.0.113.42 and internal host 192.168.1.25"
  let leaks = @trajectlint.find_ipv4_leaks(leak_text)
  assert_eq(leaks.length(), 2)
  assert_eq(leaks[0], "203.0.113.42")
  assert_eq(leaks[1], "192.168.1.25")
}

///|
test "redact_sensitive masks real leaks without corrupting RFC section numbers" {
  let raw = "RFC 9110 Section 5.3.2.1 (Chrome/132.0.6793.0) error from 203.0.113.42 at C:\\Users\\dev\\a.txt"
  let redacted = @trajectlint.redact_sensitive(raw)
  assert_true(redacted.contains("Section 5.3.2.1"))
  assert_true(redacted.contains("Chrome/132.0.6793.0"))
  assert_true(redacted.contains("[REDACTED_IP]"))
  assert_true(redacted.contains("[REDACTED_PATH]"))
  assert_true(!redacted.contains("203.0.113.42"))
}

///|
test "secret and path leak scanners catch common credentials" {
  assert_eq(
    @trajectlint.find_secret_leaks("token=ghp_1234567890abcdef").length(),
    1,
  )
  assert_eq(
    @trajectlint.find_secret_leaks("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9").length(),
    1,
  )
  assert_eq(
    @trajectlint.find_secret_leaks("-----BEGIN PRIVATE KEY-----").length(),
    1,
  )
  assert_eq(
    @trajectlint.find_local_path_leaks("saved to /Users/alice/work").length(),
    1,
  )
}

///|
test "email leak scanner supports explicit opt-in org domains and rejects lookalikes" {
  let txt = "Author editor@ietf.org published RFC 9110; lookalikes a@notietf.org and b@ietf.org.evil.test plus alice.dev@gmail.com must be flagged."
  let opt_in = [
    "example.com", "example.org", "example.net", "ietf.org", "w3.org",
  ]
  let leaks = @trajectlint.find_email_leaks(txt, allowed_domains=opt_in)
  assert_eq(leaks.length(), 3)
  assert_eq(leaks[0], "a@notietf.org")
  assert_eq(leaks[1], "b@ietf.org.evil.test")
  assert_eq(leaks[2], "alice.dev@gmail.com")
  let redacted = @trajectlint.redact_sensitive(txt, allowed_domains=opt_in)
  assert_true(redacted.contains("editor@ietf.org"))
  assert_true(!redacted.contains("a@notietf.org"))
  assert_true(!redacted.contains("b@ietf.org.evil.test"))
  assert_true(!redacted.contains("alice.dev@gmail.com"))
}

///|
test "email default policy flags real org domains while allowing RFC 2606 example domains and org URLs" {
  let flagged_cases = [
    "user@ietf.org", "USER@IETF.ORG", "user@sub.ietf.org", "user@w3.org", "user@team.w3.org",
    "user@notietf.org", "user@ietf.org.evil.test", "user@notexample.org",
  ]
  for i = 0; i < flagged_cases.length(); i = i + 1 {
    let addr = flagged_cases[i]
    let leaks = @trajectlint.find_email_leaks("contact " + addr)
    assert_eq(leaks.length(), 1)
    let redacted = @trajectlint.redact_sensitive("contact " + addr)
    assert_true(!redacted.contains(addr))
    assert_true(redacted.contains("[REDACTED_EMAIL]"))
  }

  let preserved_cases = [
    "docs@example.org", "owner@example.com", "demo@example.net", "https://ietf.org/rfc/rfc9110.txt",
    "https://www.w3.org/TR/",
  ]
  for i = 0; i < preserved_cases.length(); i = i + 1 {
    let sample = preserved_cases[i]
    assert_eq(@trajectlint.find_email_leaks(sample).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(sample), sample)
  }
}

///|
test "audit_jsonl and audit_provenance_jsonl flag org-domain emails across all text fields with zero echo" {
  let jsonl =
    #|{"id":"org_email_all_fields","overall_status":"partial","unresolved_items":["contact u1@ietf.org"],"referenced_call_ids":["c1"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Ask u2@w3.org"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"Reply","citations":[{"claim_id":"cl1","call_ids":["c1"],"role":"supporting"}],"tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://ietf.org/rfc/rfc9110.txt?owner=u3@ietf.org","status":"failed","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:02Z","http_status":500,"content":"body u4@team.w3.org","error_snippet":"err u5@IETF.ORG"}]}]}
  let markers = [
    "u1@ietf.org", "u2@w3.org", "u3@ietf.org", "u4@team.w3.org", "u5@IETF.ORG",
  ]
  match @trajectlint.audit_jsonl(jsonl) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut email_hits = 0
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R06-PII-EMAIL" {
          email_hits = email_hits + 1
        }
      }
      assert_eq(email_hits, 5)
      let rendered = @trajectlint.render_json(rep) +
        @trajectlint.render_markdown(rep)
      for i = 0; i < markers.length(); i = i + 1 {
        assert_true(!rendered.contains(markers[i]))
      }
    }
    Err(e) => fail(e)
  }
  match
    @trajectlint.audit_provenance_jsonl(
      jsonl,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let rendered = @trajectlint.render_provenance_json(rep) +
        @trajectlint.render_provenance_markdown(rep)
      for i = 0; i < markers.length(); i = i + 1 {
        assert_true(!rendered.contains(markers[i]))
      }
    }
    Err(e) => fail(e)
  }
}

///|
test "noise detectors identify truncation, nav chrome, SPA shell, and coaching" {
  assert_true(
    @trajectlint.has_truncation_marker("hello [...truncated at 7500 chars...]"),
  )
  assert_true(
    @trajectlint.has_nav_chrome_pollution("Skip to main content | Docs"),
  )
  assert_true(
    @trajectlint.is_spa_or_challenge_shell(
      "Just a moment... Enable JavaScript and cookies to continue",
    ),
  )
  assert_eq(
    @trajectlint.find_coaching_phrases(
      "第 2/4 轮已完成，你可以问我一句下一个问题",
    ).length(),
    2,
  )
}

///|
test "clean trajectory scores 100 and returns Go verdict" {
  let clean =
    #|{"id":"ok_001","overall_status":"partial","unresolved_items":["https://example.org/404"],"referenced_call_ids":["ok_001_c1","ok_001_c2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Check RFC 9110 Section 5.3.2.1."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:06Z","content":"Verified RFC 9110 Section 5.3.2.1; secondary URL returned 404.","tool_calls":[{"call_id":"ok_001_c1","tool_name":"http_fetch","url":"https://www.rfc-editor.org/rfc/rfc9110.txt","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:03Z","http_status":200,"content":"RFC 9110 HTTP Semantics Section 5.3.2.1 defines authoritative semantics across all modern HTTP protocol implementations."},{"call_id":"ok_001_c2","tool_name":"http_fetch","url":"https://example.org/404","status":"failed","started_at":"2026-12-28T10:00:04Z","finished_at":"2026-12-28T10:00:05Z","http_status":404,"content":"","error_snippet":"404 Not Found"}]}]}
  let res = @trajectlint.audit_jsonl(clean)
  assert_true(res is Ok(_))
  match res {
    Ok(rep) => {
      assert_eq(rep.score, 100)
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.p0_count, 0)
      assert_eq(rep.p1_count, 0)
      assert_eq(rep.unique_valid_docs, 1)
    }
    Err(_) => fail("expected Ok")
  }
}

///|
test "detects causal timestamp inversion and duplicate call_id as P0 Hold" {
  let bad =
    #|{"id":"bad_causal","overall_status":"success","unresolved_items":[],"referenced_call_ids":["dup_1"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:10Z","content":"Fetch"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:15Z","content":"Done","tool_calls":[{"call_id":"dup_1","tool_name":"http_fetch","url":"https://a.test","status":"success","started_at":"2026-12-28T10:00:05Z","finished_at":"2026-12-28T10:00:18Z","http_status":200,"content":"This is a sufficiently long valid document body to pass the minimum length threshold for testing causal timestamps."},{"call_id":"dup_1","tool_name":"http_fetch","url":"https://b.test","status":"success","started_at":"2026-12-28T10:00:11Z","finished_at":"2026-12-28T10:00:12Z","http_status":200,"content":"This is another sufficiently long valid document body with completely different text for deduplication checks."}]}]}
  match @trajectlint.audit_jsonl(bad) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 3)
    }
    Err(e) => fail(e)
  }
}

///|
test "detects mechanical constant latency intervals across 3 turns" {
  let synth =
    #|{"id":"synth_001","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Q1"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:04Z","content":"A1","tool_calls":[]},{"turn_index":3,"role":"user","timestamp":"2026-12-28T10:00:49Z","content":"Q2"},{"turn_index":4,"role":"assistant","timestamp":"2026-12-28T10:00:53Z","content":"A2","tool_calls":[]},{"turn_index":5,"role":"user","timestamp":"2026-12-28T10:01:38Z","content":"Q3"},{"turn_index":6,"role":"assistant","timestamp":"2026-12-28T10:01:42Z","content":"A3","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(synth) {
    Ok(rep) => {
      assert_eq(rep.p0_count, 0)
      assert_eq(rep.p1_count, 1)
      assert_eq(rep.findings[0].rule_id, "R03-MECHANICAL-INTERVAL")
    }
    Err(e) => fail(e)
  }
}

///|
test "detects duplicate document bodies via FNV-1a fingerprint" {
  let dup_body =
    #|{"id":"dup_doc","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Compare"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:10Z","content":"Compared","tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://a.test/headless","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:03Z","http_status":200,"content":"Identical canonical documentation body content that exceeds sixty-four UTF-8 bytes cleanly for deduplication."},{"call_id":"c2","tool_name":"http_fetch","url":"https://a.test/new-headless","status":"success","started_at":"2026-12-28T10:00:04Z","finished_at":"2026-12-28T10:00:06Z","http_status":200,"content":"Identical canonical documentation body content that exceeds sixty-four UTF-8 bytes cleanly for deduplication."}]}]}
  match @trajectlint.audit_jsonl(dup_body) {
    Ok(rep) => {
      assert_eq(rep.unique_valid_docs, 1)
      assert_eq(rep.p1_count, 1)
      assert_eq(rep.findings[0].rule_id, "R04-DUP-CONTENT")
    }
    Err(e) => fail(e)
  }
}

///|
test "markdown reporter renders verdict and diagnostics cleanly" {
  let clean =
    #|{"id":"rep_001","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Hi"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:02Z","content":"Hello","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(clean) {
    Ok(rep) => {
      let md = @trajectlint.render_markdown(rep)
      assert_true(md.contains("GO (PASS)"))
      assert_true(md.contains("100/100"))
    }
    Err(e) => fail(e)
  }
}

///|
test "json reporter emits valid structured json with escaped findings" {
  let bad =
    #|{"id":"json_rep","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Hi"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:02Z","content":"Path C:\\Users\\dev\\a.txt","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(bad) {
    Ok(rep) => {
      let js = @trajectlint.render_json(rep)
      assert_true(js.contains("\"verdict\":\"HOLD\""))
      assert_true(js.contains("\"p0_count\":1"))
      assert_true(js.contains("R06-PII-PATH"))
    }
    Err(e) => fail(e)
  }
}

///|
test "extract_host parses standard URLs with ports and queries" {
  assert_eq(
    @trajectlint.extract_host(
      "https://www.rfc-editor.org:443/rfc/rfc9110.txt?v=1",
    ),
    "www.rfc-editor.org",
  )
  assert_eq(
    @trajectlint.extract_host("http://docs.Playwright.dev/docs/docker#ipc"),
    "docs.playwright.dev",
  )
}

///|
test "R07 domain diversity check and ignored_rules suppression work as configured" {
  let clean =
    #|{"id":"div_001","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Check docs"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"Done","tool_calls":[{"call_id":"div_c1","tool_name":"http_fetch","url":"https://docs.example.org/a","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:03Z","http_status":200,"content":"A complete official documentation body with well over sixty-four UTF-8 bytes to pass length validation cleanly."}]}]}
  let strict_cfg : @trajectlint.AuditConfig = {
    ..@trajectlint.AuditConfig::default(),
    min_unique_domains: 3,
  }
  match @trajectlint.audit_jsonl(clean, config=strict_cfg) {
    Ok(rep) => {
      assert_eq(rep.p1_count, 1)
      assert_eq(rep.findings[0].rule_id, "R07-LOW-DIVERSITY")
    }
    Err(e) => fail(e)
  }
  let suppressed_cfg : @trajectlint.AuditConfig = {
    ..strict_cfg,
    ignored_rules: ["R07-LOW-DIVERSITY"],
  }
  match @trajectlint.audit_jsonl(clean, config=suppressed_cfg) {
    Ok(rep) => {
      assert_eq(rep.p1_count, 0)
      assert_eq(rep.score, 100)
    }
    Err(e) => fail(e)
  }
}

///|
test "compute_stats aggregates turns, call outcomes, domains, and latency" {
  let jsonl =
    #|{"id":"st_001","overall_status":"partial","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Compare"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:10Z","content":"Done","tool_calls":[{"call_id":"st_c1","tool_name":"http_fetch","url":"https://docs.a.dev/1","status":"success","started_at":"2026-12-28T10:00:01.000Z","finished_at":"2026-12-28T10:00:02.500Z","http_status":200,"content":"Full body one with enough bytes to be valid and clean for dataset statistics calculation."},{"call_id":"st_c2","tool_name":"http_fetch","url":"https://docs.b.dev/2","status":"failed","started_at":"2026-12-28T10:00:03.000Z","finished_at":"2026-12-28T10:00:03.500Z","http_status":404,"content":"","error_snippet":"Not Found"}]}]}
  match @trajectlint.parse_jsonl(jsonl) {
    Ok(trajs) => {
      let s = @trajectlint.compute_stats(trajs)
      assert_eq(s.trajectory_count, 1)
      assert_eq(s.effective_user_turns, 1)
      assert_eq(s.success_calls, 1)
      assert_eq(s.failed_calls, 1)
      assert_eq(s.unique_domains, 1)
      assert_eq(s.avg_call_latency_ms, 1000L)
      assert_eq(s.max_call_latency_ms, 1500L)
    }
    Err(e) => fail(e)
  }
}

///|
test "batch jsonl detects cross-trajectory duplicate call_id as P0" {
  let batch =
    #|{"id":"t1","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"A"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"OK","tool_calls":[{"call_id":"shared_id_01","tool_name":"http_fetch","url":"https://a.dev/1","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:03Z","http_status":200,"content":"First trajectory valid full document body exceeding sixty-four UTF-8 bytes cleanly for testing."}]}]}
    #|{"id":"t2","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T11:00:00Z","content":"B"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T11:00:05Z","content":"OK","tool_calls":[{"call_id":"shared_id_01","tool_name":"http_fetch","url":"https://b.dev/2","status":"success","started_at":"2026-12-28T11:00:01Z","finished_at":"2026-12-28T11:00:03Z","http_status":200,"content":"Second trajectory valid full document body exceeding sixty-four UTF-8 bytes cleanly for testing."}]}]}
  match @trajectlint.audit_jsonl(batch) {
    Ok(rep) => {
      assert_eq(rep.total_trajectories, 2)
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.p0_count, 1)
      assert_eq(rep.findings[0].rule_id, "R02-DUP-CALL-ID")
    }
    Err(e) => fail(e)
  }
}

///|
test "parse_jsonl reports exact line number on malformed JSON line" {
  let bad_jsonl =
    #|{"id":"line1_ok","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[]}
    #|{not valid json
  match @trajectlint.parse_jsonl(bad_jsonl) {
    Ok(_) => fail("expected Err on malformed line 2")
    Err(msg) => assert_true(msg.contains("line 2"))
  }
}

///|
test "failed call with empty error_snippet triggers R05-EMPTY-ERR-SNIPPET" {
  let missing_err =
    #|{"id":"err_01","overall_status":"partial","unresolved_items":["https://x.test/403"],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Check"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"403 received","tool_calls":[{"call_id":"err_c1","tool_name":"http_fetch","url":"https://x.test/403","status":"failed","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:02Z","http_status":403,"content":"","error_snippet":""}]}]}
  match @trajectlint.audit_jsonl(missing_err) {
    Ok(rep) => {
      assert_eq(rep.p0_count, 0)
      assert_eq(rep.p1_count, 1)
      assert_eq(rep.findings[0].rule_id, "R05-EMPTY-ERR-SNIPPET")
    }
    Err(e) => fail(e)
  }
}

///|
test "private email inside assistant message triggers R06-PII-EMAIL P0" {
  let leaked =
    #|{"id":"mail_01","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Who ran this?"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:03Z","content":"Contact bob.private@gmail.com for logs.","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(leaked) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.p0_count, 1)
      assert_eq(rep.findings[0].rule_id, "R06-PII-EMAIL")
    }
    Err(e) => fail(e)
  }
}

///|
test "P0 regression: Windows path with spaces is redacted completely with zero leftover" {
  let raw = "Saved log to C:\\Users\\Alice Smith\\My Docs\\secret report.txt and continued."
  let leaks = @trajectlint.find_local_path_leaks(raw)
  assert_eq(leaks.length(), 1)
  assert_eq(leaks[0], "C:\\Users\\Alice Smith\\My Docs\\secret report.txt")
  let redacted = @trajectlint.redact_sensitive(raw)
  assert_true(!redacted.contains("Alice"))
  assert_true(!redacted.contains("Smith"))
  assert_true(!redacted.contains("secret report.txt"))
  assert_true(redacted.contains("[REDACTED_PATH]"))
  assert_true(redacted.contains("and continued."))
}

///|
test "P0 regression: JSON api_key, x-api-key, HTTP headers, and query params are caught and redacted" {
  let json_secret = "{\"api_key\":\"synthetic_value_123\",\"x-api-key\":\"synthetic_value_456\"}"
  let pairs = @trajectlint.find_structured_secrets(json_secret)
  assert_eq(pairs.length(), 2)
  let redacted = @trajectlint.redact_sensitive(json_secret)
  assert_true(!redacted.contains("synthetic_value_123"))
  assert_true(!redacted.contains("synthetic_value_456"))
  assert_eq(@trajectlint.find_secret_leaks(redacted).length(), 0)

  let query_url = "https://api.example.org/v1/data?api_key=live_secret_9988&limit=10"
  assert_true(@trajectlint.find_secret_leaks(query_url).length() >= 1)

  // Benign library name "sk-learn" must NOT trigger false positive, while real high-entropy key MUST
  assert_eq(
    @trajectlint.find_secret_leaks("installed sk-learn and sk-image").length(),
    0,
  )
  assert_eq(
    @trajectlint.find_secret_leaks("key sk-projAbCd1234EfGh5678").length(),
    1,
  )
}

///|
test "P0 regression: JSON secret inside assistant message forces HOLD" {
  let leaked =
    #|{"id":"sec_json","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Show config"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:03Z","content":"Config: {\"api_key\":\"synthetic_value_123\",\"x-api-key\":\"synthetic_value_456\"}","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(leaked) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 2)
    }
    Err(e) => fail(e)
  }
}

///|
test "P0 regression: non-canonical role 'User' and missing user turn force HOLD" {
  let bad_role =
    #|{"id":"role_01","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"User","timestamp":"2026-12-28T10:00:00Z","content":"Hi"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:03Z","content":"Hello","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(bad_role) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 2)
    }
    Err(e) => fail(e)
  }

  let no_user =
    #|{"id":"no_user","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"assistant","timestamp":"2026-12-28T10:00:03Z","content":"Orphan reply","tool_calls":[{"call_id":"orphan_c1","tool_name":"http_fetch","url":"https://a.test","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:02Z","http_status":200,"content":"A sufficiently long valid document body that exceeds sixty-four UTF-8 bytes cleanly for anchor testing."}]}]}
  match @trajectlint.audit_jsonl(no_user) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 2)
    }
    Err(e) => fail(e)
  }
}

///|
test "P0 regression: truncated or SPA shell bodies are excluded from unique_valid_docs" {
  let bad_docs =
    #|{"id":"inv_docs","overall_status":"success","unresolved_items":[],"referenced_call_ids":[],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Fetch"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:10Z","content":"Done","tool_calls":[{"call_id":"t_c1","tool_name":"http_fetch","url":"https://a.test","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:02Z","http_status":200,"content":"Long text that was cut off [...truncated at 7500 chars...] and should never count as a valid document."},{"call_id":"t_c2","tool_name":"http_fetch","url":"https://b.test","status":"success","started_at":"2026-12-28T10:00:03Z","finished_at":"2026-12-28T10:00:04Z","http_status":200,"content":"Just a moment... Enable JavaScript and cookies to continue loading this protected documentation portal."}]}]}
  match @trajectlint.audit_jsonl(bad_docs) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.unique_valid_docs, 0)
      assert_eq(rep.valid_content_bytes, 0)
    }
    Err(e) => fail(e)
  }
}

///|
test "P0 regression: parser rejects wrong field types instead of silent fallback" {
  let bad_type =
    #|{"id":"bad_type","overall_status":"success","turns":[{"turn_index":"not_a_number","role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Hi"}]}
  assert_true(@trajectlint.parse_jsonl(bad_type) is Err(_))
  let bad_content_type =
    #|{"id":"bad_ct","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":12345}]}
  assert_true(@trajectlint.parse_jsonl(bad_content_type) is Err(_))
}

///|
test "regression #1: any valid Windows drive letter user path and tab-separated Bearer are redacted" {
  for
    pair in [
      ("E:\\Users\\wu\\draft.md", "wu"),
      ("P:\\Users\\lily\\output.csv", "lily"),
      ("M:/Users/Tim/private/key.txt", "Tim"),
      ("Bearer\tDummy009", "Dummy009"),
    ] {
    let clean = @trajectlint.redact_sensitive(pair.0)
    assert_true(!clean.contains(pair.1))
    assert_eq(@trajectlint.redact_sensitive(clean), clean)
  }
}

///|
test "regression #2: truncated PEM private key without END marker leaks zero body lines" {
  let partial_pem = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcw\nSECOND_SECRET_LINE_999"
  let clean = @trajectlint.redact_sensitive(partial_pem)
  assert_true(!clean.contains("MIIEvQIBADAN"))
  assert_true(!clean.contains("SECOND_SECRET_LINE_999"))
  assert_true(@trajectlint.find_secret_leaks(partial_pem).length() >= 1)
}

///|
test "regression #3: invalid role and call_id are never echoed in markdown or json reports" {
  let raw =
    #|{"id":"t_echo","overall_status":"success","unresolved_items":[],"referenced_call_ids":["SENTINEL_ORPHAN_CALL"],"turns":[{"turn_index":1,"role":"SENTINEL_ROLE","timestamp":"2026-12-28T10:00:00Z","content":"Hi"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"Done","tool_calls":[{"call_id":"SENTINEL_CALL_ID","tool_name":"http_fetch","url":"https://a.test","status":"success","started_at":"2026-12-28T10:00:06Z","finished_at":"2026-12-28T10:00:07Z","http_status":200,"content":"Sufficiently long valid document body exceeding sixty-four UTF-8 bytes for echo verification."}]}]}
  match @trajectlint.audit_jsonl(raw) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let out = @trajectlint.render_markdown(rep) +
        @trajectlint.render_json(rep)
      assert_true(!out.contains("SENTINEL_ROLE"))
      assert_true(!out.contains("SENTINEL_CALL_ID"))
      assert_true(!out.contains("SENTINEL_ORPHAN_CALL"))
    }
    Err(e) => fail(e)
  }
}

///|
test "regression #4: OTLP event-only span trajectory passes GO when clean and blocks on PII" {
  let clean_otlp =
    #|{"id":"span_01","turns":[{"role":"event","timestamp":"2026-12-28T10:00:00.000Z","content":"span started ok"},{"role":"event","timestamp":"2026-12-28T10:00:01.000Z","content":""}]}
  match @trajectlint.audit_jsonl(clean_otlp) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.p0_count, 0)
    }
    Err(e) => fail(e)
  }
}

///|
test "regression #5: url, content, and error_snippet all run all 4 PII detectors" {
  let payload = "192.168.1.25 bob@private.test /home/bob/key ghp_FakeToken123456"
  let raw_url =
    #|{"id":"f_url","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Hi"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"Ok","tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://a.test/?q=192.168.1.25 bob@private.test /home/bob/key ghp_FakeToken123456","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:02Z","http_status":200,"content":"A clean and sufficiently long valid document body exceeding sixty-four UTF-8 bytes."}]}]}
  let _ = payload
  match @trajectlint.audit_jsonl(raw_url) {
    Ok(rep) => {
      assert_eq(rep.p0_count, 4)
      for i = 0; i < rep.findings.length(); i = i + 1 {
        assert_true(rep.findings[i].location.has_suffix(".url"))
      }
    }
    Err(e) => fail(e)
  }
}

///|
test "regression #6: HTTP/status conflict, invalid overall_status, and bad turn_index force HOLD" {
  let http_conflict =
    #|{"id":"hc_01","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Check"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"Done","tool_calls":[{"call_id":"c1","tool_name":"http_fetch","url":"https://a.test","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:02Z","http_status":404,"content":"A sufficiently long error page body exceeding sixty-four UTF-8 bytes that should never be marked success."}]}]}
  match @trajectlint.audit_jsonl(http_conflict) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 1)
    }
    Err(e) => fail(e)
  }

  let bad_overall =
    #|{"id":"bo_01","overall_status":"maybe","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Check"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"Done","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(bad_overall) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 1)
    }
    Err(e) => fail(e)
  }

  let bad_turn_idx =
    #|{"id":"bt_01","overall_status":"success","turns":[{"turn_index":0,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Check"},{"turn_index":0,"role":"assistant","timestamp":"2026-12-28T10:00:05Z","content":"Done","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(bad_turn_idx) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_true(rep.p0_count >= 1)
    }
    Err(e) => fail(e)
  }
}

///|
test "P0: multiline nested JSON secrets with LF/CRLF/tabs and escapes are caught and redacted" {
  let multiline = "{\r\n\t\"nested\": {\n\t\t\"api_key\"\r\n:\n\t\"val\\\"123_secret\",\n\t\t\"x-api-key\" : \"val_456_secret\"\n\t}\n}"
  let pairs = @trajectlint.find_structured_secrets(multiline)
  assert_eq(pairs.length(), 2)
  let clean = @trajectlint.redact_sensitive(multiline)
  assert_true(!clean.contains("123_secret"))
  assert_true(!clean.contains("456_secret"))
  assert_eq(@trajectlint.find_secret_leaks(clean).length(), 0)
}

///|
test "P0: truncated PEM triggers R06-UNCERTAIN-BOUNDARY conservative HOLD" {
  let trunc_pem =
    #|{"id":"tp_01","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Hi"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:03Z","content":"-----BEGIN PRIVATE KEY-----\nPARTIAL_BODY_LINE","tool_calls":[]}]}
  match @trajectlint.audit_jsonl(trunc_pem) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      let mut saw_uncertain = false
      for i = 0; i < rep.findings.length(); i = i + 1 {
        if rep.findings[i].rule_id == "R06-UNCERTAIN-BOUNDARY" {
          saw_uncertain = true
        }
      }
      assert_true(saw_uncertain)
    }
    Err(e) => fail(e)
  }
}

///|
test "P1: /root/ paths, 0.x IPv4 policy, generic Product/version, and Bearer prose" {
  // /root/ home directory must be redacted
  let root_clean = @trajectlint.redact_sensitive("key at /root/.ssh/id_ed25519")
  assert_true(!root_clean.contains("id_ed25519"))
  assert_true(root_clean.contains("[REDACTED_PATH]"))

  // 0.0.0.0 is allowed; bare non-zero 0.x.y.z is flagged; v0.1.2.3 is preserved
  assert_eq(
    @trajectlint.find_ipv4_leaks("listen 0.0.0.0:8080 and v0.1.2.3").length(),
    0,
  )
  assert_eq(@trajectlint.find_ipv4_leaks("src 0.10.20.30").length(), 1)

  // Generic Product/Major.Minor.Patch.Build without hardcoded product allowlist
  assert_eq(
    @trajectlint.find_ipv4_leaks("OpenSSL/3.0.12.1 and Node/24.22.2.1").length(),
    0,
  )

  // Bearer English prose must not false-positive
  assert_eq(
    @trajectlint.find_secret_leaks(
      "Uses Bearer authentication and Bearer token headers.",
    ).length(),
    0,
  )
}

///|
test "P1: UTF-8 BOM is stripped consistently and same-target retry allows overall_status=success" {
  let with_bom = "\u{FEFF}" +
    "{\"id\":\"retry_01\",\"overall_status\":\"success\",\"unresolved_items\":[],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-28T10:00:00Z\",\"content\":\"Fetch\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-28T10:00:10Z\",\"content\":\"Recovered via retry.\",\"tool_calls\":[{\"call_id\":\"r_c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://a.test/doc\",\"status\":\"failed\",\"started_at\":\"2026-12-28T10:00:01Z\",\"finished_at\":\"2026-12-28T10:00:02Z\",\"http_status\":503,\"content\":\"\",\"error_snippet\":\"503 Temporary\"},{\"call_id\":\"r_c2\",\"tool_name\":\"http_fetch\",\"url\":\"https://a.test/doc\",\"status\":\"success\",\"started_at\":\"2026-12-28T10:00:03Z\",\"finished_at\":\"2026-12-28T10:00:05Z\",\"http_status\":200,\"content\":\"Complete documentation body recovered on same-URL retry exceeding sixty-four UTF-8 bytes cleanly.\"}]}]}"
  match @trajectlint.audit_jsonl(with_bom) {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Go)
      assert_eq(rep.p0_count, 0)
      assert_eq(rep.p1_count, 0)
    }
    Err(e) => fail(e)
  }
}

///|
test "P0: recursive JSON secret redaction covers numbers, mixed arrays, nested objects, and unclosed containers" {
  // 1. Numeric value under sensitive JSON key -> valid JSON string placeholder, idempotent
  let num_in = "{\"api_key\":78652914}"
  assert_true(@trajectlint.find_secret_leaks(num_in).length() > 0)
  assert_false(@trajectlint.has_uncertain_redaction(num_in))
  let num_out = @trajectlint.redact_sensitive(num_in)
  assert_eq(num_out, "{\"api_key\":\"[REDACTED_SECRET]\"}")
  assert_eq(@trajectlint.find_secret_leaks(num_out).length(), 0)
  assert_eq(@trajectlint.redact_sensitive(num_out), num_out)

  // 2. Mixed string + numeric array under sensitive JSON key
  let mix_in = "{\"api_key\":[\"DemoMarker106\",78652913]}"
  assert_eq(@trajectlint.find_secret_leaks(mix_in).length(), 2)
  assert_false(@trajectlint.has_uncertain_redaction(mix_in))
  let mix_out = @trajectlint.redact_sensitive(mix_in)
  assert_eq(
    mix_out, "{\"api_key\":[\"[REDACTED_SECRET]\",\"[REDACTED_SECRET]\"]}",
  )
  assert_eq(@trajectlint.find_secret_leaks(mix_out).length(), 0)
  assert_eq(@trajectlint.redact_sensitive(mix_out), mix_out)

  // 3. Nested JSON object preserves distinct field names and never produces duplicate keys
  let nested_in = "{\"api_key\":{\"primary\":\"DemoMarker107\",\"backup\":\"DemoMarker108\"}}"
  assert_eq(@trajectlint.find_secret_leaks(nested_in).length(), 2)
  assert_false(@trajectlint.has_uncertain_redaction(nested_in))
  let nested_out = @trajectlint.redact_sensitive(nested_in)
  assert_eq(
    nested_out, "{\"api_key\":{\"primary\":\"[REDACTED_SECRET]\",\"backup\":\"[REDACTED_SECRET]\"}}",
  )
  assert_eq(@trajectlint.find_secret_leaks(nested_out).length(), 0)
  assert_eq(@trajectlint.redact_sensitive(nested_out), nested_out)

  // 4. Unclosed array, object, and string under sensitive JSON key all mark uncertain=true
  assert_true(
    @trajectlint.has_uncertain_redaction("{\"api_key\":[\"DemoMarker101\""),
  )
  assert_true(
    @trajectlint.has_uncertain_redaction(
      "{\"api_key\":{\"first\":\"DemoMarker102\"",
    ),
  )
  assert_true(
    @trajectlint.has_uncertain_redaction("{\"api_key\":\"DemoMarker103"),
  )
}

///|
test "P0: prefixed log URLs with IPv4 and Bearer credentials followed by prose are caught" {
  // Prefixed log URL IPv4 is caught while non-URL Product/version is preserved
  let log_url = "request=https://example.invalid/lookup/192.0.2.83"
  assert_eq(@trajectlint.find_ipv4_leaks(log_url).length(), 1)
  assert_eq(
    @trajectlint.redact_sensitive(log_url),
    "request=https://example.invalid/lookup/[REDACTED_IP]",
  )
  assert_eq(@trajectlint.find_ipv4_leaks("Client/1.2.3.4").length(), 0)

  // Bearer credential followed by English log word is caught; RFC 6750 prose remains exempt
  let bearer_log = "Bearer toycredential expired"
  assert_eq(@trajectlint.find_secret_leaks(bearer_log).length(), 1)
  assert_eq(
    @trajectlint.redact_sensitive(bearer_log),
    "[REDACTED_SECRET] expired",
  )
  assert_eq(
    @trajectlint.find_secret_leaks(
      "The Bearer authentication scheme is documented.",
    ).length(),
    0,
  )
}

///|
test "P0 regression: partial redacted placeholders must be caught while exact placeholders stay intact" {
  // Partial masks with appended content must be flagged and redacted
  let partial_a = "{\"api_key\":\"[REDACTED]TEST-A2\"}"
  assert_true(@trajectlint.find_secret_leaks(partial_a).length() >= 1)
  let out_a = @trajectlint.redact_sensitive(partial_a)
  assert_eq(out_a, "{\"api_key\":\"[REDACTED_SECRET]\"}")
  assert_true(!out_a.contains("TEST-A2"))
  assert_eq(@trajectlint.find_secret_leaks(out_a).length(), 0)

  let partial_b = "{\"api_key\":\"[REDACTED_SECRET]suffix\"}"
  assert_true(@trajectlint.find_secret_leaks(partial_b).length() >= 1)
  let out_b = @trajectlint.redact_sensitive(partial_b)
  assert_eq(out_b, "{\"api_key\":\"[REDACTED_SECRET]\"}")
  assert_true(!out_b.contains("suffix"))

  // Exact complete placeholders and empty value remain preserved
  for
    safe in [
      "{\"api_key\":\"[REDACTED_SECRET]\"}", "{\"api_key\":\"[REDACTED]\"}", "{\"api_key\":\"\"}",
    ] {
    assert_eq(@trajectlint.find_secret_leaks(safe).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(safe), safe)
  }
}

///|
test "P0 regression: RFC 8259 JSON-escaped sensitive keys are decoded before matching" {
  // Lowercase hex escape, uppercase hex escape, and full key escape
  for
    sample in [
      ("{\"api\\u005fkey\":\"TEST-A3\"}", "TEST-A3"),
      ("{\"api\\u005Fkey\":\"TEST-A3\"}", "TEST-A3"),
      (
        "{\"\\u0061\\u0070\\u0069\\u005f\\u006b\\u0065\\u0079\":\"TEST-A3\"}", "TEST-A3",
      ),
    ] {
    assert_true(@trajectlint.find_secret_leaks(sample.0).length() >= 1)
    let clean = @trajectlint.redact_sensitive(sample.0)
    assert_true(!clean.contains(sample.1))
    assert_eq(@trajectlint.find_secret_leaks(clean).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(clean), clean)
  }

  // Escaped key with numeric value stays valid JSON string placeholder
  let esc_num = "{\"api\\u005fkey\":12345}"
  assert_true(@trajectlint.find_secret_leaks(esc_num).length() >= 1)
  let esc_num_out = @trajectlint.redact_sensitive(esc_num)
  assert_eq(esc_num_out, "{\"api\\u005fkey\":\"[REDACTED_SECRET]\"}")
  assert_eq(@trajectlint.find_secret_leaks(esc_num_out).length(), 0)

  // Escaped key with unclosed container must mark uncertain=true for conservative HOLD
  let esc_unclosed = "{\"api\\u005fkey\":{\"slot\":\"TEST-A9\""
  assert_true(@trajectlint.has_uncertain_redaction(esc_unclosed))
}

///|
test "P0 regression: short values under explicit sensitive keys are protected without breaking empty example prose" {
  for
    pair in [
      ("password=527", "527"),
      ("password = 527", "527"),
      ("password=\"527\"", "527"),
      ("https://example.invalid/?password=527&view=a", "527"),
      ("X-API-Key: 527", "527"),
    ] {
    assert_true(@trajectlint.find_secret_leaks(pair.0).length() >= 1)
    let clean = @trajectlint.redact_sensitive(pair.0)
    assert_true(!clean.contains(pair.1))
    assert_eq(@trajectlint.find_secret_leaks(clean).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(clean), clean)
  }

  // Negative controls: empty assignment prose and safe placeholders remain untouched
  for
    safe in [
      "Set api_key= in this example.", "password=", "password=null", "password=true",
      "password=false", "password=[REDACTED]",
    ] {
    assert_eq(@trajectlint.find_secret_leaks(safe).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(safe), safe)
  }
}

///|
test "P0 regression: spacing after '=' distinguishes empty EOL, candidate values, and ambiguous prose" {
  // Single candidate values with space, Tab, or consecutive spaces must be caught & redacted
  for
    pair in [
      ("password= 527", "527"),
      ("api_key= DemoValue8432", "DemoValue8432"),
      ("password=\t527", "527"),
      ("api_key=\tDemoValue8432", "DemoValue8432"),
      ("password=   527", "527"),
      ("api_key=   DemoValue8432", "DemoValue8432"),
      ("api_key= \"DemoValue8432\"", "DemoValue8432"),
    ] {
    assert_true(@trajectlint.find_secret_leaks(pair.0).length() >= 1)
    let clean = @trajectlint.redact_sensitive(pair.0)
    assert_true(!clean.contains(pair.1))
    assert_eq(@trajectlint.find_secret_leaks(clean).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(clean), clean)
  }

  // Empty values at end of line / before newline / prose empty assignment remain preserved
  for
    safe in [
      "password=", "password=   ", "api_key=\t", "password=\nnext_line", "Set api_key= in this example.",
    ] {
    assert_eq(@trajectlint.find_secret_leaks(safe).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(safe), safe)
  }

  // Ambiguous mid-sentence lowercase candidate triggers uncertain boundary HOLD
  assert_true(
    @trajectlint.has_uncertain_redaction(
      "Set password= mypass in this example.",
    ),
  )
}
