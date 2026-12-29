///|
/// Severity level of an audit finding.
#derive(Eq, Debug)
pub(all) enum Severity {
  P0Critical
  P1Warning
  P2Info
}

///|
/// Overall release verdict for a trajectory dataset.
#derive(Eq, Debug)
pub(all) enum Verdict {
  Go
  Hold
}

///|
/// Execution status of a single tool call inside an agent turn.
#derive(Eq, Debug)
pub(all) enum CallStatus {
  Success
  Partial
  Failed
}

///|
/// A single tool invocation (e.g., http_fetch, search, read_file) made by an agent.
#derive(Eq, Debug)
pub(all) struct ToolCall {
  call_id : String
  tool_name : String
  url : String
  status : CallStatus
  started_at : String
  finished_at : String
  http_status : Int32
  content : String
  error_snippet : String
  reported_bytes : Int32
}

///|
/// A single conversation turn in an agent trajectory.
#derive(Eq, Debug)
pub(all) struct Turn {
  turn_index : Int32
  role : String
  timestamp : String
  content : String
  tool_calls : Array[ToolCall]
}

///|
/// A full multi-turn agent trajectory record (one JSONL line).
#derive(Eq, Debug)
pub(all) struct Trajectory {
  id : String
  overall_status : String
  turns : Array[Turn]
  unresolved_items : Array[String]
  referenced_call_ids : Array[String]
}

///|
/// A single audit diagnostic emitted by trajectlint.
#derive(Eq, Debug)
pub(all) struct Finding {
  rule_id : String
  severity : Severity
  trajectory_id : String
  location : String
  message : String
}

///|
/// Configuration knobs for trajectory auditing.
#derive(Eq, Debug)
pub(all) struct AuditConfig {
  min_go_score : Int32
  min_valid_content_bytes : Int32
  min_unique_domains : Int32
  check_coaching_phrases : Bool
  check_mechanical_intervals : Bool
  ignored_rules : Array[String]
}

///|
/// Default strict audit configuration suitable for AI Lab trajectory QA.
pub fn AuditConfig::default() -> AuditConfig {
  {
    min_go_score: 85,
    min_valid_content_bytes: 64,
    min_unique_domains: 0,
    check_coaching_phrases: true,
    check_mechanical_intervals: true,
    ignored_rules: [],
  }
}

///|
/// Full audit report returned by `audit_trajectories`.
#derive(Eq, Debug)
pub(all) struct AuditReport {
  score : Int32
  verdict : Verdict
  p0_count : Int32
  p1_count : Int32
  p2_count : Int32
  total_trajectories : Int32
  total_calls : Int32
  unique_valid_docs : Int32
  valid_content_bytes : Int32
  findings : Array[Finding]
}
