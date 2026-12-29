///|
/// Render an AuditReport as a clean Markdown QA report suitable for CI or AI Lab review.
pub fn render_markdown(report : AuditReport) -> String {
  let buf = StringBuilder()
  let verdict_str = match report.verdict {
    Go => "GO (PASS)"
    Hold => "HOLD (BLOCKED)"
  }
  buf.write_string("# TrajectLint Audit Report\n\n")
  buf.write_string(
    "- **Verdict**: `" +
    verdict_str +
    "` (**" +
    report.score.to_string() +
    "/100**)\n",
  )
  buf.write_string(
    "- **Findings**: P0=" +
    report.p0_count.to_string() +
    ", P1=" +
    report.p1_count.to_string() +
    ", P2=" +
    report.p2_count.to_string() +
    "\n",
  )
  buf.write_string(
    "- **Coverage**: " +
    report.total_trajectories.to_string() +
    " trajectories, " +
    report.total_calls.to_string() +
    " tool calls, " +
    report.unique_valid_docs.to_string() +
    " distinct bodies summed per trajectory (" +
    report.valid_content_bytes.to_string() +
    " UTF-8 bytes)\n",
  )
  if report.findings.length() == 0 {
    buf.write_string("\nNo active rule matched.\n")
  } else {
    buf.write_string("\n## Diagnostics\n\n")
    for i = 0; i < report.findings.length(); i = i + 1 {
      let f = report.findings[i]
      let sev = match f.severity {
        P0Critical => "P0"
        P1Warning => "P1"
        P2Info => "P2"
      }
      let safe_traj = "traj#" + content_fingerprint(f.trajectory_id)
      buf.write_string(
        "- [" +
        sev +
        "] `" +
        f.rule_id +
        "` (" +
        safe_traj +
        " @ " +
        f.location +
        "): " +
        f.message +
        "\n",
      )
    }
  }
  buf.to_string()
}

///|
/// Escape a string for safe embedding inside a JSON string literal (RFC 8259).
fn escape_json_str(s : String) -> String {
  let chars = s.to_array()
  let buf = StringBuilder()
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    match c {
      '"' => buf.write_string("\\\"")
      '\\' => buf.write_string("\\\\")
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      _ => buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
/// Render an AuditReport as a structured RFC 8259 JSON string for CI/automation pipelines.
pub fn render_json(report : AuditReport) -> String {
  let buf = StringBuilder()
  let verdict_str = match report.verdict {
    Go => "GO"
    Hold => "HOLD"
  }
  buf.write_string("{")
  buf.write_string("\"verdict\":\"" + verdict_str + "\",")
  buf.write_string("\"score\":" + report.score.to_string() + ",")
  buf.write_string("\"p0_count\":" + report.p0_count.to_string() + ",")
  buf.write_string("\"p1_count\":" + report.p1_count.to_string() + ",")
  buf.write_string("\"p2_count\":" + report.p2_count.to_string() + ",")
  buf.write_string(
    "\"total_trajectories\":" + report.total_trajectories.to_string() + ",",
  )
  buf.write_string("\"total_calls\":" + report.total_calls.to_string() + ",")
  buf.write_string(
    "\"unique_valid_docs\":" + report.unique_valid_docs.to_string() + ",",
  )
  buf.write_string(
    "\"valid_content_bytes\":" + report.valid_content_bytes.to_string() + ",",
  )
  buf.write_string("\"findings\":[")
  for i = 0; i < report.findings.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    let f = report.findings[i]
    let sev = match f.severity {
      P0Critical => "P0"
      P1Warning => "P1"
      P2Info => "P2"
    }
    let safe_traj = "traj#" + content_fingerprint(f.trajectory_id)
    buf.write_string("{\"rule_id\":\"" + escape_json_str(f.rule_id) + "\",")
    buf.write_string("\"severity\":\"" + sev + "\",")
    buf.write_string(
      "\"trajectory_ref\":\"" + escape_json_str(safe_traj) + "\",",
    )
    buf.write_string("\"location\":\"" + escape_json_str(f.location) + "\",")
    buf.write_string("\"message\":\"" + escape_json_str(f.message) + "\"}")
  }
  buf.write_string("]}")
  buf.to_string()
}
