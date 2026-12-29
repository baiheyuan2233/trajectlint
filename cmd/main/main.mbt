///|
fn main {
  println("============================================================")
  println("  TrajectLint v0.2.0 — Pure MoonBit Agent Trajectory QA")
  println("============================================================\n")

  // Demo 1: Clean, compliant multi-turn trajectory (including RFC 9110 Section 5.3.2.1 & real 404)
  let clean_jsonl =
    #|{"id":"traj_clean_001","overall_status":"partial","unresolved_items":["https://example.org/404-spec"],"referenced_call_ids":["traj_clean_001_call_001","traj_clean_001_call_002"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T15:44:20.000Z","content":"Verify RFC 9110 Section 5.3.2.1 HTTP semantics and check the legacy spec URL."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T15:44:25.120Z","content":"Per RFC 9110 Section 5.3.2.1 and Chrome/132.0.6793.0 docs, RFC 9110 obsoletes RFC 7231. The legacy spec URL returned HTTP 404.","tool_calls":[{"call_id":"traj_clean_001_call_001","tool_name":"http_fetch","url":"https://www.rfc-editor.org/rfc/rfc9110.txt","status":"success","started_at":"2026-12-28T15:44:20.400Z","finished_at":"2026-12-28T15:44:21.850Z","http_status":200,"content":"RFC 9110 HTTP Semantics (Section 5.3.2.1) obsoletes RFC 7231 and defines standard method semantics across HTTP versions."},{"call_id":"traj_clean_001_call_002","tool_name":"http_fetch","url":"https://example.org/404-spec","status":"failed","started_at":"2026-12-28T15:44:22.100Z","finished_at":"2026-12-28T15:44:22.900Z","http_status":404,"content":"","error_snippet":"404 Not Found - Legacy endpoint moved"}]}]}
  match @lib.audit_jsonl(clean_jsonl) {
    Ok(report) => {
      println("[Demo 1: Clean Trajectory]")
      println(@lib.render_markdown(report))
    }
    Err(e) => println("Demo 1 parse error: " + e)
  }

  // Demo 2: Faulty trajectory with inverted timestamp, duplicate call_id, PII IP/path leak, truncation, coaching
  let bad_jsonl =
    #|{"id":"traj_bad_001","overall_status":"success","unresolved_items":["https://example.org/missing"],"referenced_call_ids":["call_001","call_missing_999"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-28T15:00:00Z","content":"Fetch docs"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-28T15:00:04Z","content":"Done! 第 1/4 轮已完成，你可以问我一句下一个问题。本地路径在 C:\\Users\\alice\\secret.txt","tool_calls":[{"call_id":"call_001","tool_name":"http_fetch","url":"https://docs.example.com/a","status":"success","started_at":"2026-12-28T15:00:05Z","finished_at":"2026-12-28T15:00:06Z","http_status":200,"content":"Skip to main content ... body [...truncated at 7500 chars...]"},{"call_id":"call_001","tool_name":"http_fetch","url":"https://api.github.com/rate","status":"failed","started_at":"2026-12-28T15:00:01Z","finished_at":"2026-12-28T15:00:02Z","http_status":403,"content":"","error_snippet":"API rate limit exceeded for 203.0.113.42"}]}]}
  match @lib.audit_jsonl(bad_jsonl) {
    Ok(report) => {
      println("[Demo 2: Faulty Trajectory Caught by TrajectLint]")
      println(@lib.render_markdown(report))
    }
    Err(e) => println("Demo 2 parse error: " + e)
  }

  // Demo 3: Context-aware redaction preserving RFC section numbers & RFC 2606 example domains only
  let sample = "RFC 9110 Section 5.3.2.1 (Chrome/132.0.6793.0, docs@example.org, editor@ietf.org) failed for 203.0.113.42 (alice@gmail.com) at C:\\Users\\dev\\logs"
  println("[Demo 3: Context-Aware Redaction]")
  println("After : " + @lib.redact_sensitive(sample))

  // Demo 4: Structured JSON Report + Dataset Telemetry Stats
  match @lib.parse_jsonl(clean_jsonl) {
    Ok(trajs) => {
      let stats = @lib.compute_stats(trajs)
      let report = @lib.audit_trajectories(trajs)
      println("\n[Demo 4: Dataset Telemetry & JSON Output]")
      println(
        "Stats : trajectories=" +
        stats.trajectory_count.to_string() +
        ", user_turns=" +
        stats.effective_user_turns.to_string() +
        ", success=" +
        stats.success_calls.to_string() +
        ", failed=" +
        stats.failed_calls.to_string() +
        ", unique_domains=" +
        stats.unique_domains.to_string() +
        ", avg_latency_ms=" +
        stats.avg_call_latency_ms.to_string(),
      )
      println("JSON  : " + @lib.render_json(report))
    }
    Err(e) => println("Demo 4 error: " + e)
  }
}
