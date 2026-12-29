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
    " unique valid docs (" +
    report.valid_content_bytes.to_string() +
    " UTF-8 bytes)\n",
  )
  if report.findings.length() == 0 {
    buf.write_string("\nAll checks passed with zero defects.\n")
  } else {
    buf.write_string("\n## Diagnostics\n\n")
    for i = 0; i < report.findings.length(); i = i + 1 {
      let f = report.findings[i]
      let sev = match f.severity {
        P0Critical => "P0"
        P1Warning => "P1"
        P2Info => "P2"
      }
      buf.write_string(
        "- [" +
        sev +
        "] `" +
        f.rule_id +
        "` (" +
        f.trajectory_id +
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
