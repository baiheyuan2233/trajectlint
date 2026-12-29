///|
/// Same successful fetch for each case. Only the parameter under test changes.
fn inspect_case(
  name : String,
  finish : String,
  reference : String,
  tool : String,
  expected_step : Bool,
  expected_rule : String,
) -> Unit {
  let raw = "From 192.0.2.43 we fetched the paper. Results show a reduction in latency from server-side caching on this synthetic request."
  let body = @scrub.redact(raw).text
  let clean = @scrub.verify_clean(body) && !body.contains("192.0.2.43")
  let call : @tl.ToolCall = {
    call_id: "read-1",
    tool_name: tool,
    url: "https://example.invalid/paper",
    status: Success,
    started_at: "2026-12-01T10:00:01Z",
    finished_at: finish,
    http_status: 200,
    content: body,
    error_snippet: "",
    reported_bytes: @tl.utf8_byte_len(body),
  }
  let row : @tl.Trajectory = {
    id: name,
    overall_status: "success",
    unresolved_items: [],
    referenced_call_ids: [reference],
    turns: [
      {
        turn_index: 1,
        role: "user",
        timestamp: "2026-12-01T10:00:00Z",
        content: "Read the paper and explain the effect of caching.",
        tool_calls: [],
      },
      {
        turn_index: 2,
        role: "assistant",
        timestamp: "2026-12-01T10:00:04Z",
        content: "The paper reports lower latency.",
        tool_calls: [call],
      },
    ],
  }
  let actual = row.turns[1].tool_calls.map(fn(c) { c.tool_name })
  let steps = @traj.failed_step(actual[:], ["http_fetch"]) is None
  let report = @tl.audit_trajectories([row])
  let ok = report.verdict is @tl.Verdict::Go
  let mut rule = ""
  for finding in report.findings {
    if rule != "" {
      rule = rule + ","
    }
    rule = rule + finding.rule_id
  }
  let release = clean && steps && ok
  println("\{name} | \{clean} | \{steps} | \{ok} | \{rule} | \{release}")
  if !clean ||
    steps != expected_step ||
    rule != expected_rule ||
    ok != (expected_rule == "") ||
    release != (name == "valid") {
    abort("unexpected verdict")
  }
}

///|
fn main {
  let early = "2026-12-01T10:00:03Z"
  let late = "2026-12-01T10:00:06Z"
  println(
    "case | scrub_clean | expected_steps | trajectlint_go | rule | release",
  )
  inspect_case("valid", early, "read-1", "http_fetch", true, "")
  inspect_case(
    "late", late, "read-1", "http_fetch", true, "R01-AFTER-ASSISTANT",
  )
  inspect_case("missing", early, "read-2", "http_fetch", true, "R02-ORPHAN-REF")
  inspect_case("wrong_step", early, "read-1", "cache_lookup", false, "")
  // Negative control: two independent integrity failures must both be visible.
  inspect_case(
    "both", late, "read-2", "http_fetch", true, "R01-AFTER-ASSISTANT,R02-ORPHAN-REF",
  )
}
