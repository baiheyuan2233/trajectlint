///|
test "OpenHands preserves KV extras secrets, flags unknown timezone, never fabricates provenance, and detects zero echo" {
  let sample =
    #|{"permissions":"public","feedback":"positive","trajectory":[{"source":"agent","action":"run","timestamp":"2026-12-29T10:00:00","message":"Running cmd","content":"clean","extras":{"api_key":"SynthOhSecret_991"}},{"source":"environment","observation":"run","timestamp":"2026-12-29T10:00:01Z","content":"email owner@ietf.org","message":"ok","extras":{}},{"source":"agent","action":"finish","content":"done","message":"done","extras":{}}]}
  match @trajectlint_openhands.audit_openhands(sample, 16384) {
    Ok(rep) => {
      assert_eq(rep.rows, 1)
      assert_eq(rep.events, 3)
      assert_eq(rep.action_events, 2)
      assert_eq(rep.observation_events, 1)
      assert_eq(rep.with_timestamp, 2)
      assert_eq(rep.missing_timestamp, 1)
      assert_eq(rep.with_timezone, 1)
      assert_eq(rep.unknown_timezone, 1)
      assert_eq(rep.with_citations, 0)
      assert_eq(rep.with_delivery, 0)
      assert_eq(rep.answer_provenance, "unavailable")
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(rep.extras_stats.changed >= 1)
      assert_true(rep.content_stats.changed >= 1)
      assert_eq(rep.non_idempotent, 0)
      let js = @trajectlint_openhands.render_openhands_json(rep)
      assert_true(!js.contains("SynthOhSecret_991"))
      assert_true(!js.contains("owner@ietf.org"))
      assert_true(!js.contains("api_key"))
    }
    Err(e) => fail(e)
  }
}

///|
test "OpenHands oversized field sets incomplete=true and flags suspected base64 without claiming decoded" {
  let big_prefix = "data:application/octet-stream;base64," +
    "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo=".repeat(40)
  let rec =
    #|{"permissions":"public","trajectory":[{"source":"environment","observation":"read","timestamp":"2026-12-29T10:00:00","content":"
  let tail =
    #|","message":"ok","extras":{}}]}
  let full = rec + big_prefix + tail
  match @trajectlint_openhands.audit_openhands(full, 128) {
    Ok(rep) => {
      assert_eq(rep.skipped_large, 1)
      assert_eq(rep.incomplete, true)
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
      assert_true(rep.suspected_encoded_not_decoded >= 1)
      assert_true(rep.utf8_bytes_skipped > 128)
    }
    Err(e) => fail(e)
  }
}

///|
test "OpenHands truncated PEM marks uncertain boundary and incomplete=true" {
  let sample =
    #|{"permissions":"public","trajectory":[{"source":"agent","action":"run","timestamp":"2026-12-29T10:00:00Z","content":"-----BEGIN PRIVATE KEY----- truncated","message":"ok","extras":{}}]}
  match @trajectlint_openhands.audit_openhands(sample, 16384) {
    Ok(rep) => {
      assert_true(rep.uncertain_boundaries >= 1)
      assert_eq(rep.incomplete, true)
      assert_eq(rep.privacy_verdict, "HOLD")
      assert_eq(rep.publishable, false)
    }
    Err(e) => fail(e)
  }
}

///|
test "OpenHands clean synthetic record stays privacy GO yet answer_provenance unavailable and publishable=false" {
  let clean =
    #|{"permissions":"public","trajectory":[{"source":"agent","action":"message","timestamp":"2026-12-29T10:00:00","content":"Hello synthetic test","message":"ok","extras":{"step":1}}]}
  match @trajectlint_openhands.audit_openhands(clean, 16384) {
    Ok(rep) => {
      assert_eq(rep.privacy_verdict, "GO")
      assert_eq(rep.incomplete, false)
      assert_eq(rep.answer_provenance, "unavailable")
      assert_eq(rep.publishable, false)
      assert_eq(rep.non_idempotent, 0)
    }
    Err(e) => fail(e)
  }
}
