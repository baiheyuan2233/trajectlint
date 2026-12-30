///|
/// Pure MoonBit native trajectory recording SDK for agent runtimes (`v0.3.0`).
/// Records: `trace_id`, `call_id`, `parent_call_id`, `started_at`, `finished_at`,
/// `delivered_at`, `answer_at`, `citation_ids`, `retry_of`.
///
/// Anti-fabrication guarantee: omitted `delivered_at` (for async calls) and
/// omitted `citations` are NEVER synthesized or guessed. Exporting and auditing
/// such traces produces `HOLD` with explicit `Unverifiable` diagnostics.

///|
#derive(Eq, Debug)
pub(all) struct RecordedCitation {
  claim_id : String
  citation_ids : Array[String]
  role : ClaimRole
}

///|
pub struct TraceRecorder {
  trace_id : String
  mut overall_status : String
  turns : Array[Turn]
  call_meta : Array[CallProvenanceMeta]
  turn_meta : Array[TurnProvenanceMeta]
  unresolved_items : Array[String]
  recorded_call_ids : Array[String]
  parent_links : Array[(String, String)]
  pending_calls_by_turn : Map[Int32, Array[ToolCall]]
}

///|
/// Create a new pure MoonBit trajectory recorder scoped to `trace_id`.
pub fn TraceRecorder::new(
  trace_id : String,
  overall_status~ : String = "success",
) -> TraceRecorder {
  {
    trace_id,
    overall_status,
    turns: [],
    call_meta: [],
    turn_meta: [],
    unresolved_items: [],
    recorded_call_ids: [],
    parent_links: [],
    pending_calls_by_turn: Map([]),
  }
}

///|
/// Update overall trajectory status (e.g. `"success"`, `"partial"`, `"failed"`).
pub fn TraceRecorder::set_overall_status(
  self : TraceRecorder,
  status : String,
) -> Unit {
  self.overall_status = status
}

///|
/// Record a user prompt turn.
pub fn TraceRecorder::record_user_turn(
  self : TraceRecorder,
  turn_index : Int32,
  timestamp : String,
  content : String,
) -> Unit {
  self.turns.push({
    turn_index,
    role: "user",
    timestamp,
    content,
    tool_calls: [],
  })
}

///|
/// Record a tool invocation belonging to `turn_index`.
/// `parent_call_id` and `parallel_group` are kept strictly SEPARATE: sharing a
/// parent call NEVER grants parallel overlap permission! Explicit `parallel_group`
/// is required for legitimate overlapping execution.
/// NEVER fabricates `delivered_at`, `started_at`, or `finished_at`.
pub fn TraceRecorder::record_tool_call(
  self : TraceRecorder,
  turn_index : Int32,
  call_id : String,
  parent_call_id~ : String = "",
  parallel_group~ : String = "",
  tool_name : String,
  url~ : String = "",
  status : CallStatus,
  started_at~ : String = "",
  finished_at~ : String = "",
  execution_mode~ : CallExecutionMode = Unspecified,
  delivered_at~ : String = "",
  retry_of~ : String = "",
  http_status~ : Int32 = 0,
  content~ : String = "",
  error_snippet~ : String = "",
) -> Unit {
  let tc : ToolCall = {
    call_id,
    tool_name,
    url,
    status,
    started_at,
    finished_at,
    http_status,
    content,
    error_snippet,
    reported_bytes: if content != "" {
      utf8_byte_len(content)
    } else {
      0
    },
  }
  match self.pending_calls_by_turn.get(turn_index) {
    Some(arr) => arr.push(tc)
    None => self.pending_calls_by_turn.set(turn_index, [tc])
  }
  if parent_call_id != "" {
    self.parent_links.push((call_id, parent_call_id))
  }
  self.call_meta.push({
    call_id,
    execution_mode,
    delivered_at,
    retry_of,
    parallel_group,
  })
  if call_id != "" {
    self.recorded_call_ids.push(call_id)
  }
}

///|
/// Record an assistant answer turn with its exact `answer_at` timestamp and
/// explicit claim-level `citations`. Passing an empty array records a turn
/// with missing citations — NEVER fabricates synthetic citation links.
pub fn TraceRecorder::record_assistant_answer(
  self : TraceRecorder,
  turn_index : Int32,
  answer_at : String,
  content : String,
  citations~ : Array[RecordedCitation] = [],
) -> Unit {
  let ans_cits : Array[AnswerCitation] = []
  for rc in citations {
    ans_cits.push({
      claim_id: rc.claim_id,
      call_ids: rc.citation_ids,
      role: rc.role,
    })
  }
  if !ans_cits.is_empty() {
    self.turn_meta.push({ turn_index, citations: ans_cits, })
  }
  self.turns.push({
    turn_index,
    role: "assistant",
    timestamp: answer_at,
    content,
    tool_calls: [],
  })
}

///|
/// Materialize the recorded trace into a `ProvenanceTrajectory` attaching all
/// recorded tool calls to their owning turns without synthesizing missing fields.
pub fn TraceRecorder::to_provenance_trajectory(
  self : TraceRecorder,
) -> ProvenanceTrajectory {
  let built_turns : Array[Turn] = []
  let attached : Map[Int32, Bool] = Map([])
  for t in self.turns {
    let calls = match self.pending_calls_by_turn.get(t.turn_index) {
      Some(arr) => {
        attached.set(t.turn_index, true)
        arr
      }
      None => t.tool_calls
    }
    built_turns.push({ ..t, tool_calls: calls, })
  }
  {
    trajectory: {
      id: self.trace_id,
      overall_status: self.overall_status,
      turns: built_turns,
      unresolved_items: self.unresolved_items,
      referenced_call_ids: self.recorded_call_ids,
    },
    provenance: {
      trajectory_id: self.trace_id,
      call_meta: self.call_meta,
      turn_meta: self.turn_meta,
    },
  }
}

///|
/// Export recorded trajectory as strict publishable JSONL.
pub fn TraceRecorder::to_publishable_jsonl(self : TraceRecorder) -> String {
  serialize_provenance_trajectory(self.to_provenance_trajectory()) + "\n"
}

///|
/// Run strict publishable audit directly on the recorded trace.
pub fn TraceRecorder::audit_strict(
  self : TraceRecorder,
) -> Result[ProvenanceAuditReport, String] {
  audit_publishable_jsonl(self.to_publishable_jsonl())
}

///|
/// Export versioned paired metadata JSON (`trajectlint-recorder/v1`) retaining
/// explicit `parent_call_id` links separately from `parallel_group`.
pub fn TraceRecorder::to_paired_metadata_json(self : TraceRecorder) -> String {
  let buf = StringBuilder()
  buf.write_string("{\"schema\":\"trajectlint-recorder/v1\",\"trace_id\":\"")
  buf.write_string(escape_json_str(self.trace_id))
  buf.write_string("\",\"parent_links\":[")
  for i = 0; i < self.parent_links.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    let (child, parent) = self.parent_links[i]
    buf.write_string("{\"call_id\":\"")
    buf.write_string(escape_json_str(child))
    buf.write_string("\",\"parent_call_id\":\"")
    buf.write_string(escape_json_str(parent))
    buf.write_string("\"}")
  }
  buf.write_string("]}")
  buf.to_string()
}

///|
/// Run causal dependency graph & root-cause diagnosis directly on the recorded
/// trace, passing explicit `parent_call_id` edges separately from `parallel_group`.
pub fn TraceRecorder::diagnose_causal(
  self : TraceRecorder,
) -> Result[CausalDiagnosisReport, String] {
  diagnose_causal_with_parents_jsonl(
    self.to_publishable_jsonl(),
    self.parent_links,
  )
}
