///|
test "empty input and empty turns block release" {
  for raw in ["", " \n", "{\"id\":\"e\",\"turns\":[]}"] {
    match @trajectlint.audit_jsonl(raw) {
      Ok(r) => assert_true(r.verdict is @trajectlint.Verdict::Hold)
      Err(e) => fail(e)
    }
  }
}

///|
test "error credentials block release without echoing identifiers" {
  let raw =
    #|{"id":"secret@private.test","overall_status":"partial","unresolved_items":["https://example.org/404"],"referenced_call_ids":["secret@private.test_c1","secret@private.test_c2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T10:00:00Z","content":"Check RFC 9110 Section 5.3.2.1."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T10:00:06Z","content":"Verified RFC 9110 Section 5.3.2.1; secondary URL returned 404.","tool_calls":[{"call_id":"secret@private.test_c1","tool_name":"http_fetch","url":"https://www.rfc-editor.org/rfc/rfc9110.txt","status":"success","started_at":"2026-12-28T10:00:01Z","finished_at":"2026-12-28T10:00:03Z","http_status":200,"content":"RFC 9110 HTTP Semantics Section 5.3.2.1 defines authoritative semantics across all modern HTTP protocol implementations."},{"call_id":"secret@private.test_c2","tool_name":"http_fetch","url":"https://example.org/404","status":"failed","started_at":"2026-12-28T10:00:04Z","finished_at":"2026-12-28T10:00:05Z","http_status":404,"content":"","error_snippet":"404 Authorization: Bearer TEST_SENTINEL_123"}]}]}
  match @trajectlint.audit_jsonl(raw) {
    Ok(r) => {
      assert_true(r.verdict is @trajectlint.Verdict::Hold)
      let out = @trajectlint.render_markdown(r) + @trajectlint.render_json(r)
      assert_true(!out.contains("TEST_SENTINEL"))
      assert_true(!out.contains("secret@private"))
      assert_true(out.contains("error_snippet"))
    }
    Err(e) => fail(e)
  }
}

///|
test "IP ranges preserve identical section numbers and adjacent IP" {
  assert_eq(
    @trajectlint.redact_sensitive("Section 5.3.2.1 IP 5.3.2.1"),
    "Section 5.3.2.1 IP [REDACTED_IP]",
  )
  assert_eq(
    @trajectlint.redact_sensitive("Section 5.3.2.1 IP 192.168.1.25"),
    "Section 5.3.2.1 IP [REDACTED_IP]",
  )
}

///|
test "full secret and home path replacement is stable" {
  for
    raw in [
      "Bearer SENTINEL", "sk-SENTINEL", "D:\\Users\\SENTINEL\\file", "/home/SENTINEL/doc",
      "-----BEGIN PRIVATE KEY-----\nSENTINEL\n-----END PRIVATE KEY-----", "https://host/?api_key=SENTINEL&x=2",
    ] {
    let clean = @trajectlint.redact_sensitive(raw)
    assert_true(!clean.contains("SENTINEL"))
    assert_eq(@trajectlint.redact_sensitive(clean), clean)
  }
}

///|
test "report output does not repeat user text" {
  let raw =
    #|{"id":"SENTINEL","turns":[{"role":"user","timestamp":"2026-01-01T00:00:00Z","content":"SENTINEL@private.test 10.33.22.11"}]}
  match @trajectlint.audit_jsonl(raw) {
    Ok(r) => {
      assert_eq(r.p0_count, 2)
      let out = @trajectlint.render_markdown(r) + @trajectlint.render_json(r)
      assert_true(!out.contains("SENTINEL"))
      assert_true(!out.contains("10.33.22.11"))
    }
    Err(e) => fail(e)
  }
}

///|
test "standalone package name is safe across delimiters and case" {
  for
    text in [
      "sk-learn", "sk-learn tutorial", "(SK-Learn).", "使用 sk-learn，训练模型。",
      "pip install sk-learn==1.5.0", "sk-learn.",
    ] {
    assert_eq(@trajectlint.find_secret_leaks(text).length(), 0)
    assert_eq(@trajectlint.redact_sensitive(text), text)
  }
}

///|
test "package spelling inside credentials must still trigger" {
  for
    text in [
      "sk-learnXYZ123", "sk-learn-TEST", "sk-learn_987", "sk-learn.foo", "Bearer sk-learn",
      "api_key=sk-learn", "X-API-Key: sk-learn", "sk-proj-TEST123",
    ] {
    assert_eq(@trajectlint.find_secret_leaks(text).length(), 1)
    assert_eq(@trajectlint.redact_sensitive(text), "[REDACTED_SECRET]")
  }
  assert_eq(
    @trajectlint.redact_sensitive("sk-learn and sk-learn123"),
    "sk-learn and [REDACTED_SECRET]",
  )
}

///|
test "single-pass ASCII lower helpers handle non-ASCII, mixed case, short-circuit, and long bodies" {
  assert_true(
    @trajectlint.has_truncation_marker("prefix [...TrUnCaTeD at 7500...]"),
  )
  assert_true(
    @trajectlint.has_truncation_marker("中文前缀 CONTENT TRUNCATED 后缀"),
  )
  assert_true(
    @trajectlint.is_spa_or_challenge_shell(
      "🚀 EnAbLe JaVaScRiPt AnD cOoKiEs To CoNtInUe",
    ),
  )
  assert_true(
    @trajectlint.has_nav_chrome_pollution("  SkIp To MaIn CoNtEnT header"),
  )
  assert_false(
    @trajectlint.has_nav_chrome_pollution(
      "X".repeat(420) + " Skip to main content",
    ),
  )
  let long_clean = "a".repeat(2048) + " 中文内容🚀 " + "b".repeat(2048)
  assert_false(@trajectlint.has_truncation_marker(long_clean))
  assert_false(@trajectlint.is_spa_or_challenge_shell(long_clean))
  assert_eq(@trajectlint.find_coaching_phrases("Please ASK ME THIS NEXT!"), [
    "ask me this next",
  ])
  assert_eq(@trajectlint.utf8_byte_len("A中🚀"), 8)
  assert_eq(@trajectlint.content_fingerprint("abc").length(), 16)
}

///|
test "is_clean_identifier matches redact_sensitive equivalence across clean and dirty inputs" {
  let samples = [
    "", "call_123", "fetch_url", "https://example.com/docs", "中文标识符_01",
    "contact@ietf.org", "user@example.com", "sk-proj-TEST123", "api_key=sk-learn",
    "Bearer tok_1234567890", "email: bob@w3.org", "id_with_12345678901", "prefix_13812345678_suffix",
    "prefix\ncontact@company.com", "foo_bar_baz-99.v1",
  ]
  for s in samples {
    let expected = @trajectlint.redact_sensitive(s) == s &&
      !@trajectlint.has_uncertain_redaction(s)
    assert_eq(@trajectlint.is_clean_identifier(s), expected)
  }
}
