///|
fn make_clean_stream_line(idx : Int32, cid : String) -> String {
  let sec = idx % 50
  let s0 = if sec < 10 { "0" + sec.to_string() } else { sec.to_string() }
  let s1 = if sec + 1 < 10 {
    "0" + (sec + 1).to_string()
  } else {
    (sec + 1).to_string()
  }
  let s2 = if sec + 2 < 10 {
    "0" + (sec + 2).to_string()
  } else {
    (sec + 2).to_string()
  }
  let s4 = if sec + 4 < 10 {
    "0" + (sec + 4).to_string()
  } else {
    (sec + 4).to_string()
  }
  "{\"id\":\"st_" +
  idx.to_string() +
  "\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"" +
  cid +
  "\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:" +
  s0 +
  "Z\",\"content\":\"Fetch doc.\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:" +
  s4 +
  "Z\",\"content\":\"Done.\",\"citations\":[{\"claim_id\":\"cl_" +
  idx.to_string() +
  "\",\"call_ids\":[\"" +
  cid +
  "\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"" +
  cid +
  "\",\"tool_name\":\"http_fetch\",\"url\":\"https://s.invalid/" +
  idx.to_string() +
  "\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:" +
  s1 +
  "Z\",\"finished_at\":\"2026-12-29T10:00:" +
  s2 +
  "Z\",\"http_status\":200,\"content\":\"Synthetic streaming document body number " +
  idx.to_string() +
  " exceeding sixty-four UTF-8 bytes cleanly.\"}]}]}"
}

///|
test "ProvenanceStreamSession matches full-batch across chunk sizes including cross-batch duplicate call_id revocation" {
  // Line 1 and Line 120 share call_id "dup_cross" -> BOTH must become Unverifiable & HOLD!
  let buf = StringBuilder()
  let lines : Array[String] = []
  for i = 1; i <= 120; i = i + 1 {
    let cid = if i == 1 || i == 120 {
      "dup_cross"
    } else {
      "cid_" + i.to_string()
    }
    let l = make_clean_stream_line(i, cid)
    lines.push(l)
    if i > 1 {
      buf.write_char('\n')
    }
    buf.write_string(l)
  }
  let full_jsonl = buf.to_string()
  let full_rep = match
    @trajectlint.audit_provenance_jsonl(
      full_jsonl,
      config=@trajectlint.ProvenanceConfig::strict(),
    ) {
    Ok(r) => r
    Err(e) => fail(e)
  }
  assert_eq(full_rep.verdict, @trajectlint.Verdict::Hold)
  assert_eq(full_rep.summary.verified_citations, 118)
  assert_eq(full_rep.summary.unverifiable_citations, 2)

  // Verify exact equivalence at chunk sizes 1, 7, 64, 256
  let sizes = [1, 7, 64, 256]
  for si = 0; si < sizes.length(); si = si + 1 {
    let sz = sizes[si]
    let sess = @trajectlint.ProvenanceStreamSession::new(
      config=@trajectlint.ProvenanceConfig::strict(),
    )
    let mut i = 0
    while i < lines.length() {
      let cb = StringBuilder()
      let mut j = 0
      while j < sz && i + j < lines.length() {
        cb.write_string(lines[i + j])
        cb.write_char('\n')
        j = j + 1
      }
      match sess.feed_jsonl(cb.to_string()) {
        Ok(_) => ()
        Err(e) => fail(e)
      }
      i = i + sz
    }
    let sr = match sess.finish() {
      Ok(r) => r
      Err(e) => fail(e)
    }
    assert_eq(sr.verdict, full_rep.verdict)
    assert_eq(sr.score, full_rep.score)
    assert_eq(sr.p0_count, full_rep.p0_count)
    assert_eq(sr.base.total_trajectories, full_rep.base.total_trajectories)
    assert_eq(sr.base.total_calls, full_rep.base.total_calls)
    assert_eq(sr.summary.total_citations, full_rep.summary.total_citations)
    assert_eq(
      sr.summary.verified_citations,
      full_rep.summary.verified_citations,
    )
    assert_eq(
      sr.summary.unverifiable_citations,
      full_rep.summary.unverifiable_citations,
    )
    assert_eq(sr.summary.failed_citations, full_rep.summary.failed_citations)
  }
}

///|
test "ProvenanceStreamSession bounds findings without swallowing P0 counts or HOLD verdict" {
  let sess = @trajectlint.ProvenanceStreamSession::new(
    config=@trajectlint.ProvenanceConfig::strict(),
    max_findings=2,
  )
  for i = 1; i <= 5; i = i + 1 {
    // Missing citations -> P0 on every line
    let l = "{\"id\":\"m_" +
      i.to_string() +
      "\",\"overall_status\":\"success\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"Hi\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"No cit.\",\"tool_calls\":[]}]}\n"
    match sess.feed_jsonl(l) {
      Ok(_) => ()
      Err(e) => fail(e)
    }
  }
  match sess.finish() {
    Ok(rep) => {
      assert_eq(rep.verdict, @trajectlint.Verdict::Hold)
      assert_eq(rep.p0_count, 5)
      assert_eq(rep.findings.length(), 2)
      assert_eq(sess.truncated_findings_count(), 3)
    }
    Err(e) => fail(e)
  }
}

///|
test "B2 exact call_id scanner handles JSON escapes and forced hash-bucket collisions" {
  let l1 = "{\"id\":\"t1\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"{\\\"call_id\\\":\\\"decoy\\\"}\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"ok\",\"tool_calls\":[{\"call_id\":\"a\\u005fb\",\"tool_name\":\"http_fetch\",\"url\":\"https://x.invalid/1\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"x\"}]}]}"
  let l2 = "{\"id\":\"t2\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"hi\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"ok\",\"tool_calls\":[{\"call_id\":\"a_b\",\"tool_name\":\"http_fetch\",\"url\":\"https://x.invalid/2\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"y\"}]}]}"
  let l3 = "{\"id\":\"t3\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"hi\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"ok\",\"tool_calls\":[{\"call_id\":\"a_c\",\"tool_name\":\"http_fetch\",\"url\":\"https://x.invalid/3\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"z\"}]}]}"
  let dups = @trajectlint.b2_find_duplicate_call_ids_jsonl(
    l1 + "\n" + l2 + "\n" + l3,
  )
  assert_eq(dups.length(), 1)
  assert_eq(dups[0], "a_b")
  let ids1 : Array[String] = []
  @trajectlint.scan_line_call_ids(l1, ids1)
  assert_eq(ids1.length(), 1)
  assert_eq(ids1[0], "a_b")
  // Forced collision test using whitebox-free ExactBucketSet behavior via duplicate check
  let b1 = "{\"id\":\"c1\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"\",\"tool_calls\":[{\"call_id\":\"Ea\",\"tool_name\":\"t\",\"url\":\"\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"\"}]}]}"
  let b2 = "{\"id\":\"c2\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"\",\"tool_calls\":[{\"call_id\":\"FB\",\"tool_name\":\"t\",\"url\":\"\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"\"}]}]}"
  assert_eq(
    @trajectlint.b2_find_duplicate_call_ids_jsonl(b1 + "\n" + b2).length(),
    0,
  )
}
