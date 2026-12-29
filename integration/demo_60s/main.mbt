///|
/// Genuine Three-Library 60-Second Comparison Demo:
///   1. 123123213weqw/moon_scrub@0.5.2  -> @scrub.redact + @scrub.verify_clean
///   2. moonbitstack/mooneval@0.2.2     -> @traj.failed_step
///   3. baiheyuan2233/trajectlint@0.2.0 -> @tl.audit_jsonl (legacy GO) vs
///      @tl.audit_provenance_jsonl(..., ProvenanceConfig::strict()) (HOLD R08-FUTURE-EVIDENCE)
fn check_scrub_clean(text : String) -> Bool {
  let res = @scrub.redact(text)
  @scrub.verify_clean(res.text) && res.text == text
}

///|
fn main {
  let bad_jsonl =
    #|{"id":"demo_future_evidence","overall_status":"success","unresolved_items":[],"referenced_call_ids":["call_1","call_2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Compare caching findings in paper A and paper B."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:04Z","content":"Paper B reports lower tail latency from server-side caching.","citations":[{"claim_id":"claim_b_latency","call_ids":["call_2"],"role":"supporting"}],"tool_calls":[{"call_id":"call_1","tool_name":"http_fetch","url":"https://docs.invalid/paper-a","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic paper A body confirming baseline caching throughput without sensitive values or errors."}]},{"turn_index":3,"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"Now fetch paper B to verify the tail latency claim."},{"turn_index":4,"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"Paper B has now been fetched and reviewed.","citations":[{"claim_id":"claim_b_confirm","call_ids":["call_2"],"role":"supporting"}],"tool_calls":[{"call_id":"call_2","tool_name":"http_fetch","url":"https://docs.invalid/paper-b","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic paper B body reporting lower tail latency from server-side caching with clean content."}]}]}
  let fixed_jsonl =
    #|{"id":"demo_future_evidence_fixed","overall_status":"success","unresolved_items":[],"referenced_call_ids":["call_1","call_2"],"turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"Compare caching findings in paper A and paper B."},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:04Z","content":"Paper A establishes baseline caching throughput.","citations":[{"claim_id":"claim_a_baseline","call_ids":["call_1"],"role":"supporting"}],"tool_calls":[{"call_id":"call_1","tool_name":"http_fetch","url":"https://docs.invalid/paper-a","status":"success","started_at":"2026-12-29T10:00:01Z","finished_at":"2026-12-29T10:00:03Z","http_status":200,"content":"Synthetic paper A body confirming baseline caching throughput without sensitive values or errors."}]},{"turn_index":3,"role":"user","timestamp":"2026-12-29T10:00:10Z","content":"Now fetch paper B to verify the tail latency claim."},{"turn_index":4,"role":"assistant","timestamp":"2026-12-29T10:00:15Z","content":"Paper B reports lower tail latency from server-side caching, alongside paper A baseline.","citations":[{"claim_id":"claim_b_confirm","call_ids":["call_1","call_2"],"role":"supporting"}],"tool_calls":[{"call_id":"call_2","tool_name":"http_fetch","url":"https://docs.invalid/paper-b","status":"success","started_at":"2026-12-29T10:00:11Z","finished_at":"2026-12-29T10:00:13Z","http_status":200,"content":"Synthetic paper B body reporting lower tail latency from server-side caching with clean content."}]}]}

  // Beat 1 (00-10s): Real moon_scrub privacy check across all turn & tool texts
  let parsed_bad = match @tl.parse_jsonl(bad_jsonl) {
    Ok(rows) => rows
    Err(e) => abort("parse_jsonl failed: " + e)
  }
  let mut privacy_ok = true
  let actual_steps : Array[String] = []
  for ti = 0; ti < parsed_bad.length(); ti = ti + 1 {
    let t = parsed_bad[ti]
    for ki = 0; ki < t.turns.length(); ki = ki + 1 {
      let turn = t.turns[ki]
      if !check_scrub_clean(turn.content) {
        privacy_ok = false
      }
      for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
        let tc = turn.tool_calls[ci]
        actual_steps.push(tc.tool_name)
        if !check_scrub_clean(tc.url) ||
          !check_scrub_clean(tc.content) ||
          !check_scrub_clean(tc.error_snippet) {
          privacy_ok = false
        }
      }
    }
  }
  if !privacy_ok {
    abort("Beat 1 failed: expected moon_scrub clean=true")
  }

  // Beat 2 (10-20s): Real mooneval expected tool-step verification
  let steps_ok = @traj.failed_step(actual_steps[:], ["http_fetch", "http_fetch"])
    is None
  if !steps_ok {
    abort("Beat 2 failed: expected mooneval failed_step=None")
  }

  // Beat 3 (20-32s): Legacy trajectory-level audit_jsonl returns GO (100/100)
  let legacy_rep = match @tl.audit_jsonl(bad_jsonl) {
    Ok(r) => r
    Err(e) => abort("audit_jsonl failed: " + e)
  }
  if !(legacy_rep.verdict is @tl.Verdict::Go) || legacy_rep.score != 100 {
    abort("Beat 3 failed: expected legacy GO 100")
  }

  // Beat 4 (32-48s): Strict answer-level provenance HOLDs on future evidence
  let strict_bad = match
    @tl.audit_provenance_jsonl(bad_jsonl, config=@tl.ProvenanceConfig::strict()) {
    Ok(r) => r
    Err(e) => abort("audit_provenance_jsonl(bad) failed: " + e)
  }
  let mut future_loc = ""
  let mut future_msg = ""
  for fi = 0; fi < strict_bad.findings.length(); fi = fi + 1 {
    let f = strict_bad.findings[fi]
    if f.rule_id == "R08-FUTURE-EVIDENCE" {
      future_loc = f.location
      future_msg = f.message
    }
  }
  let rendered_bad = @tl.render_provenance_json(strict_bad) +
    @tl.render_provenance_markdown(strict_bad)
  let zero_echo = !rendered_bad.contains("call_2") &&
    !rendered_bad.contains("claim_b_latency") &&
    !rendered_bad.contains("demo_future_evidence")
  if !(strict_bad.verdict is @tl.Verdict::Hold) ||
    strict_bad.score != 75 ||
    future_loc != "turn[2].citations[1].call[1]" ||
    strict_bad.summary.verified_citations != 1 ||
    strict_bad.summary.failed_citations != 1 ||
    !zero_echo {
    abort("Beat 4 failed: unexpected strict provenance result")
  }

  // Beat 5 (48-60s): Fixed trajectory passes strict provenance GO (100/100)
  let strict_fixed = match
    @tl.audit_provenance_jsonl(
      fixed_jsonl,
      config=@tl.ProvenanceConfig::strict(),
    ) {
    Ok(r) => r
    Err(e) => abort("audit_provenance_jsonl(fixed) failed: " + e)
  }
  if !(strict_fixed.verdict is @tl.Verdict::Go) ||
    strict_fixed.score != 100 ||
    strict_fixed.summary.verified_citations != 3 ||
    strict_fixed.summary.failed_citations != 0 {
    abort("Beat 5 failed: expected fixed strict GO 100")
  }

  println("=== Genuine 3-Library 60s Comparison Demo (Pure MoonBit) ===")
  println(
    "[00-10s] moon_scrub@0.5.2  (redact+verify_clean)    : PASS (clean=\{privacy_ok})",
  )
  let mut steps_csv = ""
  for si = 0; si < actual_steps.length(); si = si + 1 {
    if si > 0 {
      steps_csv = steps_csv + ","
    }
    steps_csv = steps_csv + actual_steps[si]
  }
  println(
    "[10-20s] mooneval@0.2.2    (traj.failed_step)       : PASS (steps=[\{steps_csv}])",
  )
  println(
    "[20-32s] trajectlint@0.2.0 (audit_jsonl legacy)     : GO (score=\{legacy_rep.score}/100) <-- missed cross-turn future evidence",
  )
  println(
    "[32-48s] trajectlint@0.2.0 (strict provenance)      : HOLD (score=\{strict_bad.score}/100) @ \{future_loc} (R08-FUTURE-EVIDENCE)",
  )
  println("         message=\"\{future_msg}\" (zero_echo=\{zero_echo})")
  println(
    "[48-60s] trajectlint@0.2.0 (fixed control, strict)  : GO (score=\{strict_fixed.score}/100, verified=\{strict_fixed.summary.verified_citations}, failed=\{strict_fixed.summary.failed_citations})",
  )
}
