///|
/// Shared consumer smoke binary executed BOTH offline (against unpacked library zip + temp moon.work)
/// AND post-publish via `release_rehearsal.mjs --registry-smoke` (no moon.work, real registry install).
/// Asserts GO, HOLD (R08-FUTURE-EVIDENCE), and ERR (zero raw echo) using public API only.

///|
fn main {
  let clean = "{\"id\":\"smoke_ok\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"c1\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-30T10:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-30T10:00:05Z\",\"content\":\"a\",\"citations\":[{\"claim_id\":\"cl1\",\"call_ids\":[\"c1\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/ok\",\"status\":\"success\",\"started_at\":\"2026-12-30T10:00:01Z\",\"finished_at\":\"2026-12-30T10:00:03Z\",\"http_status\":200,\"content\":\"Synthetic verified tool output exceeding sixty-four UTF-8 bytes cleanly here.\"}]}]}"
  let future = "{\"id\":\"smoke_fut\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"c1\",\"c2\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-30T10:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-30T10:00:05Z\",\"content\":\"a1\",\"citations\":[{\"claim_id\":\"cl1\",\"call_ids\":[\"c2\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"c1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/a\",\"status\":\"success\",\"started_at\":\"2026-12-30T10:00:01Z\",\"finished_at\":\"2026-12-30T10:00:03Z\",\"http_status\":200,\"content\":\"Synthetic verified first output exceeding sixty-four UTF-8 bytes cleanly here.\"}]},{\"turn_index\":3,\"role\":\"user\",\"timestamp\":\"2026-12-30T10:00:10Z\",\"content\":\"q2\"},{\"turn_index\":4,\"role\":\"assistant\",\"timestamp\":\"2026-12-30T10:00:15Z\",\"content\":\"a2\",\"citations\":[{\"claim_id\":\"cl2\",\"call_ids\":[\"c2\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"c2\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/b\",\"status\":\"success\",\"started_at\":\"2026-12-30T10:00:11Z\",\"finished_at\":\"2026-12-30T10:00:13Z\",\"http_status\":200,\"content\":\"Synthetic verified second output exceeding sixty-four UTF-8 bytes cleanly here.\"}]}]}"
  let marker = "smoke_secret@trace.invalid"
  let bad = clean.replace(old="\"id\":\"smoke_ok\"", new="\"id\":\"" + marker + "\"")

  let ok_go = match @tl.audit_publishable_jsonl(clean) {
    Ok(r) => r.verdict is Go
    Err(_) => false
  }
  let ok_hold = match @tl.audit_publishable_jsonl(future) {
    Ok(r) => {
      let mut has_fut = false
      for f in r.findings {
        if f.rule_id == "R08-FUTURE-EVIDENCE" {
          has_fut = true
        }
      }
      !(r.verdict is Go) && has_fut
    }
    Err(_) => false
  }
  let ok_err = match @tl.audit_publishable_jsonl(bad) {
    Ok(_) => false
    Err(e) => !e.contains(marker)
  }
  if ok_go && ok_hold && ok_err {
    println("REGISTRY_SMOKE_CONSUMER_OK GO,HOLD,ERR")
  } else {
    abort("registry smoke consumer assertions failed")
  }
}
