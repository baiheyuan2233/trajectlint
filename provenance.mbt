///|
/// Execution mode of a tool call for answer-level availability semantics.
#derive(Eq, Debug)
pub(all) enum CallExecutionMode {
  Sync
  Async
  Unspecified
}

///|
/// Semantic role of a citation attached to an assistant answer.
#derive(Eq, Debug)
pub(all) enum ClaimRole {
  Supporting
  NegativeEvidence
}

///|
/// Answer-level provenance link attached to an assistant turn.
#derive(Eq, Debug)
pub(all) struct AnswerCitation {
  claim_id : String
  call_ids : Array[String]
  role : ClaimRole
}

///|
/// Optional provenance metadata associated with a single ToolCall (by call_id).
#derive(Eq, Debug)
pub(all) struct CallProvenanceMeta {
  call_id : String
  execution_mode : CallExecutionMode
  delivered_at : String
  retry_of : String
  parallel_group : String
}

///|
/// Optional provenance metadata associated with a single Turn (by turn_index).
#derive(Eq, Debug)
pub(all) struct TurnProvenanceMeta {
  turn_index : Int32
  citations : Array[AnswerCitation]
}

///|
/// Parallel provenance metadata container kept separate from `Trajectory` to preserve
/// 100% source compatibility for existing MoonBit consumers.
#derive(Eq, Debug)
pub(all) struct TrajectoryProvenance {
  trajectory_id : String
  call_meta : Array[CallProvenanceMeta]
  turn_meta : Array[TurnProvenanceMeta]
}

///|
/// Paired base trajectory and optional answer-level provenance metadata.
#derive(Eq, Debug)
pub(all) struct ProvenanceTrajectory {
  trajectory : Trajectory
  provenance : TrajectoryProvenance
}

///|
/// Configuration for answer-level evidence provenance auditing.
#derive(Eq, Debug)
pub(all) struct ProvenanceConfig {
  base : AuditConfig
  max_clock_skew_ms : Int64
  allow_parallel_calls : Bool
  strict_provenance : Bool
}

///|
/// Compatibility-mode defaults: reports missing/unverifiable evidence as P2 info
/// while still failing hard (P0) on orphan refs, future evidence, retry cycles,
/// invalid async lifecycles, and unrecovered failed evidence.
pub fn ProvenanceConfig::default() -> ProvenanceConfig {
  {
    base: AuditConfig::default(),
    max_clock_skew_ms: 0L,
    allow_parallel_calls: false,
    strict_provenance: false,
  }
}

///|
/// Strict provenance gate: any missing or unverifiable necessary evidence emits
/// P0Critical and guarantees verdict == Hold regardless of score.
pub fn ProvenanceConfig::strict() -> ProvenanceConfig {
  { ..ProvenanceConfig::default(), strict_provenance: true, }
}

///|
/// Specific reason an answer-level citation could not be conclusively verified.
#derive(Eq, Debug)
pub(all) enum UnverifiableReason {
  MissingAnswerCitations
  MissingAnswerTimestamp
  MissingCallTimestamp
  MissingDeliveryTimestamp
  AmbiguousRetryTarget
  AmbiguousDuplicateCallId
  UnscopedLegacyRef
}

///|
/// Three-state provenance verification verdict (strictly separates Unverifiable from Verified).
#derive(Eq, Debug)
pub(all) enum ProvenanceStatus {
  Verified
  Unverifiable(UnverifiableReason)
  Failed(String)
}

///|
/// Individual citation check outcome using strictly 1-based non-echoing coordinates.
#derive(Eq, Debug)
pub(all) struct CitationAuditResult {
  turn_pos : Int32
  citation_pos : Int32
  call_pos : Int32
  status : ProvenanceStatus
  skew_ms : Int64
}

///|
/// Aggregate coverage summary explicitly separating missing-citation turns from
/// declared citations that could not be verified.
#derive(Eq, Debug)
pub(all) struct AnswerProvenanceSummary {
  total_assistant_turns : Int32
  turns_with_citations : Int32
  turns_missing_citations : Int32
  total_citations : Int32
  verified_citations : Int32
  unverifiable_citations : Int32
  failed_citations : Int32
  clock_skew_tolerated_count : Int32
  not_applicable : Bool
}

///|
/// Combined base + answer-level evidence provenance report.
#derive(Eq, Debug)
pub(all) struct ProvenanceAuditReport {
  base : AuditReport
  verdict : Verdict
  score : Int32
  p0_count : Int32
  p1_count : Int32
  p2_count : Int32
  summary : AnswerProvenanceSummary
  findings : Array[Finding]
  citation_results : Array[CitationAuditResult]
}

///|
priv struct IndexedCall {
  call : ToolCall
  turn_pos : Int32
  call_pos : Int32
  start_ms : AuditInstant?
  finish_ms : AuditInstant?
  avail_ms : AuditInstant?
  is_valid_success : Bool
  lifecycle_invalid : Bool
  execution_mode : CallExecutionMode
  delivered_at : String
}

///|
fn parse_execution_mode(s : String) -> Result[CallExecutionMode, String] {
  match to_ascii_lower(s) {
    "sync" => Ok(Sync)
    "async" => Ok(Async)
    _ => Err("unknown execution_mode '" + s + "' (expected 'sync' or 'async')")
  }
}

///|
fn parse_claim_role(s : String) -> Result[ClaimRole, String] {
  match to_ascii_lower(s) {
    "supporting" => Ok(Supporting)
    "negative_evidence" => Ok(NegativeEvidence)
    _ =>
      Err(
        "unknown citation role '" +
        s +
        "' (expected 'supporting' or 'negative_evidence')",
      )
  }
}

///|
fn parse_citation_obj(j : Json) -> Result[AnswerCitation, String] {
  match j {
    Object(m) => {
      let claim_id = match get_str_strict(m, "claim_id", "") {
        Ok(v) => v
        Err(e) => return Err("citation " + e)
      }
      let call_ids = match m.get("call_ids") {
        Some(_) =>
          match get_str_array_strict(m, "call_ids") {
            Ok(arr) => arr
            Err(e) => return Err("citation " + e)
          }
        None => return Err("citation missing required field 'call_ids'")
      }
      let role_str = match get_str_strict(m, "role", "supporting") {
        Ok(v) => v
        Err(e) => return Err("citation " + e)
      }
      let role = match parse_claim_role(role_str) {
        Ok(r) => r
        Err(e) => return Err("citation: " + e)
      }
      Ok({ claim_id, call_ids, role, })
    }
    _ => Err("citation must be a JSON object")
  }
}

///|
/// Parse provenance trajectory from an already-parsed JSON root object (avoids duplicate `@json.parse`).
pub fn parse_provenance_from_json_obj(
  m : Map[String, Json],
) -> Result[ProvenanceTrajectory, String] {
  let trajectory = match parse_trajectory_from_json_obj(m) {
    Ok(t) => t
    Err(e) => return Err(e)
  }
  let call_meta : Array[CallProvenanceMeta] = []
  let turn_meta : Array[TurnProvenanceMeta] = []
  match m.get("turns") {
    Some(Array(turns_arr)) =>
      for k = 0; k < turns_arr.length(); k = k + 1 {
        match turns_arr[k] {
          Object(tm) => {
            let turn_index = trajectory.turns[k].turn_index
            let citations : Array[AnswerCitation] = []
            match tm.get("citations") {
              Some(Array(carr)) =>
                for j = 0; j < carr.length(); j = j + 1 {
                  match parse_citation_obj(carr[j]) {
                    Ok(c) => citations.push(c)
                    Err(e) =>
                      return Err("turn[" + (k + 1).to_string() + "] " + e)
                  }
                }
              Some(_) =>
                return Err(
                  "turn[" +
                  (k + 1).to_string() +
                  "] field 'citations' must be a JSON array",
                )
              None => ()
            }
            match tm.get("cited_call_ids") {
              Some(Array(ids_arr)) =>
                for j = 0; j < ids_arr.length(); j = j + 1 {
                  match ids_arr[j] {
                    String(cid) =>
                      citations.push({
                        claim_id: "",
                        call_ids: [cid],
                        role: Supporting,
                      })
                    _ =>
                      return Err(
                        "turn[" +
                        (k + 1).to_string() +
                        "] field 'cited_call_ids' must contain only JSON strings",
                      )
                  }
                }
              Some(_) =>
                return Err(
                  "turn[" +
                  (k + 1).to_string() +
                  "] field 'cited_call_ids' must be a JSON array",
                )
              None => ()
            }
            if citations.length() > 0 {
              turn_meta.push({ turn_index, citations, })
            }
            match tm.get("tool_calls") {
              Some(Array(tc_arr)) =>
                for ci = 0; ci < tc_arr.length(); ci = ci + 1 {
                  match tc_arr[ci] {
                    Object(cm) => {
                      let cid = trajectory.turns[k].tool_calls[ci].call_id
                      let execution_mode = match cm.get("execution_mode") {
                        Some(_) =>
                          match get_str_strict(cm, "execution_mode", "sync") {
                            Ok(mode_str) =>
                              match parse_execution_mode(mode_str) {
                                Ok(em) => em
                                Err(e) => return Err("tool_call: " + e)
                              }
                            Err(e) => return Err("tool_call " + e)
                          }
                        None => Unspecified
                      }
                      let delivered_at = match
                        get_str_strict(cm, "delivered_at", "") {
                        Ok(v) => v
                        Err(e) => return Err("tool_call " + e)
                      }
                      let retry_of = match get_str_strict(cm, "retry_of", "") {
                        Ok(v) => v
                        Err(e) => return Err("tool_call " + e)
                      }
                      let parallel_group = match
                        get_str_strict(cm, "parallel_group", "") {
                        Ok(v) => v
                        Err(e) => return Err("tool_call " + e)
                      }
                      if !(execution_mode is Unspecified) ||
                        delivered_at != "" ||
                        retry_of != "" ||
                        parallel_group != "" {
                        call_meta.push({
                          call_id: cid,
                          execution_mode,
                          delivered_at,
                          retry_of,
                          parallel_group,
                        })
                      }
                    }
                    _ => ()
                  }
                }
              _ => ()
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  Ok({
    trajectory,
    provenance: { trajectory_id: trajectory.id, call_meta, turn_meta, },
  })
}

///|
/// Parse a single trajectory JSON string along with optional answer-level provenance fields.
/// Existing v0.2.0 JSON inputs without provenance fields parse cleanly with empty metadata.
pub fn parse_provenance_trajectory_json(
  input : String,
) -> Result[ProvenanceTrajectory, String] {
  let clean_input = strip_bom(input)
  match check_no_duplicate_structural_keys(clean_input) {
    Ok(_) => ()
    Err(e) => return Err("JSON parse error: " + e)
  }
  let parsed = @json.parse(clean_input) catch {
    e => return Err("JSON parse error: " + e.to_string())
  }
  match parsed {
    Object(obj) => parse_provenance_from_json_obj(obj)
    _ => Err("trajectory root must be a JSON object")
  }
}

///|
/// Parse multi-line JSONL with optional answer-level provenance fields (strips leading BOM).
pub fn parse_provenance_jsonl(
  jsonl : String,
) -> Result[Array[ProvenanceTrajectory], String] {
  let clean_jsonl = strip_bom(jsonl)
  let out : Array[ProvenanceTrajectory] = []
  let mut line_no = 0
  for line in clean_jsonl.split("\n") {
    line_no = line_no + 1
    let trimmed = line.trim().to_owned()
    if trimmed == "" {
      continue
    }
    match parse_provenance_trajectory_json(trimmed) {
      Ok(pt) => out.push(pt)
      Err(e) => return Err("line " + line_no.to_string() + ": " + e)
    }
  }
  Ok(out)
}

///|
fn is_valid_success_body(
  tc : ToolCall,
  min_valid_content_bytes : Int32,
) -> Bool {
  if !(tc.status is Success) {
    return false
  }
  if tc.http_status >= 400 || (tc.http_status > 0 && tc.http_status < 200) {
    return false
  }
  let actual_bytes = utf8_byte_len(tc.content)
  if actual_bytes < min_valid_content_bytes {
    return false
  }
  let lower_body = to_ascii_lower(tc.content)
  if has_truncation_marker_lower(lower_body) ||
    is_spa_or_challenge_shell_lower(lower_body) {
    return false
  }
  true
}

///|
/// Deterministic O(C log C) merge sort for IndexedCall buckets ordered by start_ms ascending.
fn sort_indexed_calls_by_start(arr : Array[IndexedCall]) -> Array[IndexedCall] {
  let n = arr.length()
  if n <= 1 {
    return arr
  }
  let mut width = 1
  let mut src = arr
  let mut dst : Array[IndexedCall] = Array::make(n, arr[0])
  while width < n {
    let mut left = 0
    while left < n {
      let mid = if left + width < n { left + width } else { n }
      let right = if left + width * 2 < n { left + width * 2 } else { n }
      let mut i = left
      let mut j = mid
      let mut k = left
      while i < mid && j < right {
        let si = match src[i].start_ms {
          Some(v) => v
          None => AuditInstant::from_millis(0L)
        }
        let sj = match src[j].start_ms {
          Some(v) => v
          None => AuditInstant::from_millis(0L)
        }
        if si <= sj {
          dst[k] = src[i]
          i = i + 1
        } else {
          dst[k] = src[j]
          j = j + 1
        }
        k = k + 1
      }
      while i < mid {
        dst[k] = src[i]
        i = i + 1
        k = k + 1
      }
      while j < right {
        dst[k] = src[j]
        j = j + 1
        k = k + 1
      }
      left = right
    }
    let tmp = src
    src = dst
    dst = tmp
    width = width * 2
  }
  src
}

///|
/// Binary search for the first element with start_ms >= target_ms in a sorted bucket.
/// Returns `bucket.length()` if no such element exists.
fn lower_bound_start(
  bucket : Array[IndexedCall],
  target_ms : AuditInstant,
) -> Int32 {
  let mut lo = 0
  let mut hi = bucket.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    let sm = match bucket[mid].start_ms {
      Some(v) => v
      None => AuditInstant::from_millis(0L)
    }
    if sm < target_ms {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
/// 3-color DFS detecting cycles in explicit `retry_of` edges (0=unvisited, 1=visiting, 2=done).
fn detect_retry_cycle(
  id : String,
  retry_parent : Map[String, String],
  call_index : Map[String, IndexedCall],
  color : Map[String, Int32],
  in_cycle : Map[String, Bool],
) -> Bool {
  match color.get(id) {
    Some(1) => {
      in_cycle.set(id, true)
      return true
    }
    Some(2) => return false
    _ => ()
  }
  color.set(id, 1)
  match retry_parent.get(id) {
    Some(parent) =>
      if parent == id {
        in_cycle.set(id, true)
        color.set(id, 2)
        return true
      } else if call_index.contains(parent) {
        if detect_retry_cycle(parent, retry_parent, call_index, color, in_cycle) {
          in_cycle.set(id, true)
          color.set(id, 2)
          return true
        }
      }
    None => ()
  }
  color.set(id, 2)
  false
}

///|
/// Memoized earliest `avail_ms` of any valid successful descendant reachable via `retry_of`.
fn compute_earliest_recovery(
  id : String,
  retry_children : Map[String, Array[String]],
  call_index : Map[String, IndexedCall],
  in_cycle : Map[String, Bool],
  memo : Map[String, AuditInstant?],
  visited : Map[String, Bool],
) -> AuditInstant? {
  match memo.get(id) {
    Some(res) => return res
    None => ()
  }
  match (in_cycle.get(id), visited.get(id)) {
    (Some(true), _) | (_, Some(true)) => return None
    _ => ()
  }
  visited.set(id, true)
  let mut best : AuditInstant? = None
  match retry_children.get(id) {
    Some(children) =>
      for i = 0; i < children.length(); i = i + 1 {
        let child_id = children[i]
        match call_index.get(child_id) {
          Some(ch) =>
            if ch.is_valid_success {
              match ch.avail_ms {
                Some(av) =>
                  match best {
                    Some(b) => if av < b { best = Some(av) }
                    None => best = Some(av)
                  }
                None => ()
              }
            } else {
              match
                compute_earliest_recovery(
                  child_id, retry_children, call_index, in_cycle, memo, visited,
                ) {
                Some(av) =>
                  match best {
                    Some(b) => if av < b { best = Some(av) }
                    None => best = Some(av)
                  }
                None => ()
              }
            }
          None => ()
        }
      }
    None => ()
  }
  visited.set(id, false)
  memo.set(id, best)
  best
}

///|
fn is_rule_ignored(ignored_rules : Array[String], rule_id : String) -> Bool {
  for i = 0; i < ignored_rules.length(); i = i + 1 {
    if ignored_rules[i] == rule_id {
      return true
    }
  }
  false
}

///|
fn unverifiable_severity(strict_mode : Bool) -> Severity {
  if strict_mode {
    P0Critical
  } else {
    P2Info
  }
}

///|
fn unverifiable_message(
  reason : UnverifiableReason,
  strict_mode : Bool,
) -> String {
  let suffix = if strict_mode {
    " (strict provenance mode: HOLD)"
  } else {
    " (compat mode: not counted as verified)"
  }
  match reason {
    MissingAnswerCitations =>
      "Assistant turn lacks answer-level citations" + suffix
    MissingAnswerTimestamp =>
      "Cannot verify citation: assistant turn timestamp is invalid" + suffix
    MissingCallTimestamp =>
      "Cannot verify citation: referenced tool call lacks valid timestamps" +
      suffix
    MissingDeliveryTimestamp =>
      "Cannot verify citation: async tool call lacks delivered_at timestamp" +
      suffix
    AmbiguousRetryTarget =>
      "Cannot verify recovery: failed tool call has empty URL and no explicit retry_of link" +
      suffix
    AmbiguousDuplicateCallId =>
      "Cannot verify citation: referenced call_id is duplicated and ambiguous" +
      suffix
    UnscopedLegacyRef =>
      "Trajectory-level reference is not bound to any specific assistant turn" +
      suffix
  }
}

///|
/// Shared per-trajectory provenance counts returned by `audit_single_trajectory_provenance`.
priv struct SingleProvenanceCounts {
  total_assistant_turns : Int32
  turns_with_citations : Int32
  turns_missing_citations : Int32
  total_citations : Int32
  verified_citations : Int32
  unverifiable_citations : Int32
  failed_citations : Int32
  clock_skew_tolerated_count : Int32
}

///|
/// Compact citation edge kind flags for streaming retroactive duplicate revocation.
/// Base kinds occupy bits 0..2; bit 4 (`16`) indicates `R08-CLOCK-SKEW-TOLERATED` was emitted.
let edge_kind_verified : Int32 = 0

///|
let edge_kind_unverifiable : Int32 = 1

///|
let edge_kind_failed_future : Int32 = 2

///|
let edge_kind_failed_body : Int32 = 3

///|
let edge_kind_failed_stale : Int32 = 4

///|
let edge_kind_failed_lifecycle : Int32 = 5

///|
let edge_flag_has_skew : Int32 = 16

///|
fn make_citation_loc(
  turn_pos : Int32,
  cit_pos : Int32,
  ref_pos : Int32,
) -> String {
  "turn[" +
  turn_pos.to_string() +
  "].citations[" +
  cit_pos.to_string() +
  "].call[" +
  ref_pos.to_string() +
  "]"
}

///|
/// Shared per-trajectory provenance audit (Pass 1 + Pass 2 + R05 upgrade) used identically
/// by both full-batch `audit_provenance_trajectories` and streaming `ProvenanceStreamSession`.
fn audit_single_trajectory_provenance(
  pt : ProvenanceTrajectory,
  config : ProvenanceConfig,
  base_findings : Array[Finding],
  known_cross_dups : (String) -> Bool,
  citation_results_out : Array[CitationAuditResult]?,
  emit_finding : (Finding) -> Int32,
  on_citation_edge : (String, Int32, Int32, Int32, Int32, Int32, Int32) -> Unit,
) -> SingleProvenanceCounts {
  let skew = if config.max_clock_skew_ms < 0L {
    0L
  } else {
    config.max_clock_skew_ms
  }
  let traj = pt.trajectory
  let prov = pt.provenance
  let mut total_assistant_turns = 0
  let mut turns_with_citations = 0
  let mut turns_missing_citations = 0
  let mut total_citations = 0
  let mut verified_citations = 0
  let mut unverifiable_citations = 0
  let mut failed_citations = 0
  let mut clock_skew_tolerated_count = 0
  let mut strict_status_conflict = false

  // Map optional metadata by call_id and turn_index
  let call_meta_map : Map[String, CallProvenanceMeta] = Map([])
  for mi = 0; mi < prov.call_meta.length(); mi = mi + 1 {
    let cm = prov.call_meta[mi]
    call_meta_map.set(cm.call_id, cm)
  }
  let turn_meta_map : Map[Int32, Array[AnswerCitation]] = Map([])
  for mi = 0; mi < prov.turn_meta.length(); mi = mi + 1 {
    let tm = prov.turn_meta[mi]
    turn_meta_map.set(tm.turn_index, tm.citations)
  }

  // Pass 1: Index all calls, validate delivery/async lifecycle & retry_of edges
  let call_index : Map[String, IndexedCall] = Map([])
  let duplicate_call_ids : Map[String, Bool] = Map([])
  let retry_parent : Map[String, String] = Map([])
  let retry_children : Map[String, Array[String]] = Map([])
  let success_buckets : Map[String, Array[IndexedCall]] = Map([])
  let max_success_avail_by_tool : Map[String, AuditInstant] = Map([])
  let failed_or_partial_calls : Array[IndexedCall] = []
  let mut has_partial_call = false
  let mut traj_assistant_turns = 0
  let mut last_assistant_ms : AuditInstant? = None
  let all_call_ids : Array[String] = []

  for k = 0; k < traj.turns.length(); k = k + 1 {
    let turn = traj.turns[k]
    let turn_pos = k + 1
    if turn.role == "assistant" {
      traj_assistant_turns = traj_assistant_turns + 1
      match parse_audit_instant(turn.timestamp) {
        Ok(a_ms) =>
          match last_assistant_ms {
            Some(prev_max) =>
              if a_ms > prev_max {
                last_assistant_ms = Some(a_ms)
              }
            None => last_assistant_ms = Some(a_ms)
          }
        Err(_) => ()
      }
    }
    for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
      let tc = turn.tool_calls[ci]
      let call_pos = ci + 1
      let cloc = "turn[" +
        turn_pos.to_string() +
        "].call[" +
        call_pos.to_string() +
        "]"
      let (execution_mode, delivered_at, retry_of) = match
        call_meta_map.get(tc.call_id) {
        Some(cm) => (cm.execution_mode, cm.delivered_at, cm.retry_of)
        None => (Unspecified, "", "")
      }
      let start_ms : AuditInstant? = match parse_audit_instant(tc.started_at) {
        Ok(ms) => Some(ms)
        Err(_) => None
      }
      let finish_ms : AuditInstant? = match
        parse_audit_instant(tc.finished_at) {
        Ok(ms) => Some(ms)
        Err(_) => None
      }
      // Unified delivery timestamp validation across Sync, Async, and Unspecified modes
      let mut lifecycle_invalid = false
      let avail_ms : AuditInstant? = if delivered_at != "" {
        match parse_audit_instant(delivered_at) {
          Err(_) => {
            lifecycle_invalid = true
            let _ = emit_finding({
              rule_id: "R08-INVALID-ASYNC-LIFECYCLE",
              severity: P0Critical,
              trajectory_id: traj.id,
              location: cloc + ".delivered_at",
              message: "Tool call has invalid ISO-8601 delivered_at timestamp",
            })
            None
          }
          Ok(d_ms) =>
            match finish_ms {
              Some(f_ms) =>
                if d_ms < f_ms {
                  lifecycle_invalid = true
                  let _ = emit_finding({
                    rule_id: "R08-INVALID-ASYNC-LIFECYCLE",
                    severity: P0Critical,
                    trajectory_id: traj.id,
                    location: cloc + ".delivered_at",
                    message: "Tool call delivered_at is earlier than finished_at",
                  })
                  None
                } else {
                  if execution_mode is Sync && config.strict_provenance {
                    lifecycle_invalid = true
                    let _ = emit_finding({
                      rule_id: "R08-INVALID-ASYNC-LIFECYCLE",
                      severity: P0Critical,
                      trajectory_id: traj.id,
                      location: cloc + ".delivered_at",
                      message: "Explicit synchronous tool call must not declare delivered_at in strict provenance mode",
                    })
                  }
                  Some(if d_ms > f_ms { d_ms } else { f_ms })
                }
              None => None
            }
        }
      } else if execution_mode is Async {
        None
      } else {
        finish_ms
      }
      let is_valid_success = is_valid_success_body(
        tc,
        config.base.min_valid_content_bytes,
      )
      let ic : IndexedCall = {
        call: tc,
        turn_pos,
        call_pos,
        start_ms,
        finish_ms,
        avail_ms,
        is_valid_success,
        lifecycle_invalid,
        execution_mode,
        delivered_at,
      }
      if known_cross_dups(tc.call_id) {
        duplicate_call_ids.set(tc.call_id, true)
      }
      if !call_index.contains(tc.call_id) {
        call_index.set(tc.call_id, ic)
        all_call_ids.push(tc.call_id)
      } else {
        duplicate_call_ids.set(tc.call_id, true)
      }
      if tc.status is Failed {
        failed_or_partial_calls.push(ic)
      } else if tc.status is Partial {
        has_partial_call = true
      }
      if retry_of != "" {
        retry_parent.set(tc.call_id, retry_of)
        match retry_children.get(retry_of) {
          Some(arr) => arr.push(tc.call_id)
          None => retry_children.set(retry_of, [tc.call_id])
        }
      }
      if is_valid_success {
        match (start_ms, avail_ms) {
          (Some(_), Some(av)) => {
            if tc.url != "" {
              let bkey = tc.tool_name + "\u{0000}" + tc.url
              match success_buckets.get(bkey) {
                Some(arr) => arr.push(ic)
                None => success_buckets.set(bkey, [ic])
              }
            }
            match max_success_avail_by_tool.get(tc.tool_name) {
              Some(prev_max) =>
                if av > prev_max {
                  max_success_avail_by_tool.set(tc.tool_name, av)
                }
              None => max_success_avail_by_tool.set(tc.tool_name, av)
            }
          }
          _ => ()
        }
      }
    }
  }

  // Track explicit retry_of edges with mismatched tool/url so they cannot recover a parent
  let valid_retry_children : Map[String, Array[String]] = Map([])
  // Validate retry_of existence, cycles (3-color DFS), order, and target match
  let color : Map[String, Int32] = Map([])
  let in_cycle : Map[String, Bool] = Map([])
  for ci = 0; ci < all_call_ids.length(); ci = ci + 1 {
    let cid = all_call_ids[ci]
    match (call_index.get(cid), retry_parent.get(cid)) {
      (Some(ic), Some(pid)) => {
        let rloc = "turn[" +
          ic.turn_pos.to_string() +
          "].call[" +
          ic.call_pos.to_string() +
          "].retry_of"
        match call_index.get(pid) {
          None => {
            let _ = emit_finding({
              rule_id: "R08-ORPHAN-RETRY-REF",
              severity: P0Critical,
              trajectory_id: traj.id,
              location: rloc,
              message: "retry_of references a non-existent call_id",
            })
          }
          Some(parent_ic) =>
            if pid == cid {
              in_cycle.set(cid, true)
              let _ = emit_finding({
                rule_id: "R08-RETRY-CYCLE",
                severity: P0Critical,
                trajectory_id: traj.id,
                location: rloc,
                message: "retry_of forms a self-referencing cycle",
              })
            } else {
              let was_in_cycle = match in_cycle.get(cid) {
                Some(true) => true
                _ => false
              }
              if !was_in_cycle &&
                detect_retry_cycle(
                  cid, retry_parent, call_index, color, in_cycle,
                ) {
                let _ = emit_finding({
                  rule_id: "R08-RETRY-CYCLE",
                  severity: P0Critical,
                  trajectory_id: traj.id,
                  location: rloc,
                  message: "retry_of chain contains a cycle",
                })
              }
              let mut order_ok = true
              match (ic.start_ms, parent_ic.finish_ms) {
                (Some(rs), Some(pf)) =>
                  if rs < pf {
                    order_ok = false
                    let _ = emit_finding({
                      rule_id: "R08-RETRY-ORDER",
                      severity: P0Critical,
                      trajectory_id: traj.id,
                      location: rloc,
                      message: "Retry started_at precedes parent call finished_at",
                    })
                  }
                _ => ()
              }
              let target_mismatch = ic.call.tool_name !=
                parent_ic.call.tool_name ||
                (
                  ic.call.url != "" &&
                  parent_ic.call.url != "" &&
                  ic.call.url != parent_ic.call.url
                )
              if target_mismatch {
                let _ = emit_finding({
                  rule_id: "R08-RETRY-TARGET-MISMATCH",
                  severity: if config.strict_provenance {
                    P0Critical
                  } else {
                    P1Warning
                  },
                  trajectory_id: traj.id,
                  location: rloc,
                  message: "retry_of target differs in tool_name or url from parent call",
                })
              }
              let now_in_cycle = match in_cycle.get(cid) {
                Some(true) => true
                _ => false
              }
              if order_ok && !target_mismatch && !now_in_cycle {
                match valid_retry_children.get(pid) {
                  Some(arr) => arr.push(cid)
                  None => valid_retry_children.set(pid, [cid])
                }
              }
            }
        }
      }
      _ => ()
    }
  }

  // Memoize earliest explicit recovery avail_ms for valid DAG nodes (O(C))
  let recovery_memo : Map[String, AuditInstant?] = Map([])
  let recovery_visiting : Map[String, Bool] = Map([])
  for ci = 0; ci < all_call_ids.length(); ci = ci + 1 {
    let cid = all_call_ids[ci]
    let _ = compute_earliest_recovery(
      cid, valid_retry_children, call_index, in_cycle, recovery_memo, recovery_visiting,
    )
  }

  // Sort each (tool_name, url) success bucket & compute suffix minimum avail_ms (O(C log C))
  let sorted_buckets : Map[String, Array[IndexedCall]] = Map([])
  let suffix_min_avail : Map[String, Array[AuditInstant]] = Map([])
  success_buckets.each(fn(bkey, raw_arr) {
    let sorted = sort_indexed_calls_by_start(raw_arr)
    let smin : Array[AuditInstant] = Array::make(
      sorted.length(),
      AuditInstant::from_millis(0L),
    )
    let mut i = sorted.length() - 1
    while i >= 0 {
      let cur_av = match sorted[i].avail_ms {
        Some(v) => v
        None => AuditInstant::from_millis(0L)
      }
      if i == sorted.length() - 1 {
        smin[i] = cur_av
      } else {
        smin[i] = if cur_av < smin[i + 1] { cur_av } else { smin[i + 1] }
      }
      i = i - 1
    }
    sorted_buckets.set(bkey, sorted)
    suffix_min_avail.set(bkey, smin)
  })

  // Unified task-level recovery check (tool_name + url + order + delivery time <= last_assistant_ms + skew)
  if to_ascii_lower(traj.overall_status) == "success" {
    let mut unrecovered = has_partial_call || traj.unresolved_items.length() > 0
    for fi = 0; fi < failed_or_partial_calls.length(); fi = fi + 1 {
      if unrecovered {
        break
      }
      let fc = failed_or_partial_calls[fi]
      let mut recovered = false
      match recovery_memo.get(fc.call.call_id) {
        Some(Some(rec_av)) =>
          match last_assistant_ms {
            Some(la) => if rec_av.ceil_delta(la) <= skew { recovered = true }
            None => recovered = true
          }
        _ => ()
      }
      if !recovered && fc.call.url != "" {
        match fc.finish_ms {
          Some(f_end) => {
            let bkey = fc.call.tool_name + "\u{0000}" + fc.call.url
            match (sorted_buckets.get(bkey), suffix_min_avail.get(bkey)) {
              (Some(bucket), Some(smin)) => {
                let idx = lower_bound_start(bucket, f_end)
                if idx < smin.length() {
                  match last_assistant_ms {
                    Some(la) =>
                      if smin[idx].ceil_delta(la) <= skew {
                        recovered = true
                      }
                    None => recovered = true
                  }
                }
              }
              _ => ()
            }
          }
          None => ()
        }
      }
      if !recovered {
        unrecovered = true
      }
    }
    if unrecovered {
      strict_status_conflict = true
    }
  }

  // Emit base findings (upgrading R05-STATUS-CONFLICT under unified strict check)
  let mut base_r05_seen = false
  for bi = 0; bi < base_findings.length(); bi = bi + 1 {
    let f = base_findings[bi]
    if f.rule_id == "R05-STATUS-CONFLICT" {
      base_r05_seen = true
      if config.strict_provenance && strict_status_conflict {
        let _ = emit_finding({
          rule_id: f.rule_id,
          severity: P0Critical,
          trajectory_id: f.trajectory_id,
          location: f.location,
          message: f.message + " (strict provenance mode: HOLD)",
        })
        continue
      }
    }
    let _ = emit_finding(f)
  }
  if strict_status_conflict && !base_r05_seen {
    let _ = emit_finding({
      rule_id: "R05-STATUS-CONFLICT",
      severity: if config.strict_provenance {
        P0Critical
      } else {
        P1Warning
      },
      trajectory_id: traj.id,
      location: "overall_status",
      message: "Trajectory marked 'success' despite unrecovered failure under unified tool/url/order/delivery rules" +
      (if config.strict_provenance {
        " (strict provenance mode: HOLD)"
      } else {
        ""
      }),
    })
  }

  // Handle trajectories with zero assistant turns (not_applicable)
  if traj_assistant_turns == 0 {
    let _ = emit_finding({
      rule_id: "R08-UNVERIFIABLE-EVIDENCE",
      severity: unverifiable_severity(config.strict_provenance),
      trajectory_id: traj.id,
      location: "turns",
      message: if config.strict_provenance {
        "No assistant turns present; strict provenance gate requires at least one assistant answer"
      } else {
        "No assistant turns present; answer-level provenance is not applicable"
      },
    })
  }

  // Pass 2: Verify every assistant turn's answer-level citations (O(T + R log C) worst case)
  // `cloc` strings are constructed lazily ONLY when emitting a finding.
  for k = 0; k < traj.turns.length(); k = k + 1 {
    let turn = traj.turns[k]
    if turn.role != "assistant" {
      continue
    }
    let turn_pos = k + 1
    total_assistant_turns = total_assistant_turns + 1
    let turn_ms : AuditInstant? = match parse_audit_instant(turn.timestamp) {
      Ok(ms) => Some(ms)
      Err(_) => None
    }
    let citations = match turn_meta_map.get(turn.turn_index) {
      Some(arr) => arr
      None => []
    }
    if citations.length() == 0 {
      turns_missing_citations = turns_missing_citations + 1
      let _ = emit_finding({
        rule_id: "R08-UNVERIFIABLE-EVIDENCE",
        severity: unverifiable_severity(config.strict_provenance),
        trajectory_id: traj.id,
        location: "turn[" + turn_pos.to_string() + "]",
        message: unverifiable_message(
          MissingAnswerCitations,
          config.strict_provenance,
        ),
      })
      continue
    }
    turns_with_citations = turns_with_citations + 1
    for j = 0; j < citations.length(); j = j + 1 {
      let cit = citations[j]
      let cit_pos = j + 1
      if cit.call_ids.length() == 0 {
        total_citations = total_citations + 1
        unverifiable_citations = unverifiable_citations + 1
        match citation_results_out {
          Some(out) =>
            out.push({
              turn_pos,
              citation_pos: cit_pos,
              call_pos: 0,
              status: Unverifiable(MissingAnswerCitations),
              skew_ms: 0L,
            })
          None => ()
        }
        let _ = emit_finding({
          rule_id: "R08-UNVERIFIABLE-EVIDENCE",
          severity: unverifiable_severity(config.strict_provenance),
          trajectory_id: traj.id,
          location: "turn[" +
          turn_pos.to_string() +
          "].citations[" +
          cit_pos.to_string() +
          "]",
          message: unverifiable_message(
            MissingAnswerCitations,
            config.strict_provenance,
          ),
        })
        continue
      }
      for m = 0; m < cit.call_ids.length(); m = m + 1 {
        let ref_pos = m + 1
        let cid = cit.call_ids[m]
        total_citations = total_citations + 1
        if duplicate_call_ids.contains(cid) {
          unverifiable_citations = unverifiable_citations + 1
          match citation_results_out {
            Some(out) =>
              out.push({
                turn_pos,
                citation_pos: cit_pos,
                call_pos: ref_pos,
                status: Unverifiable(AmbiguousDuplicateCallId),
                skew_ms: 0L,
              })
            None => ()
          }
          let _ = emit_finding({
            rule_id: "R08-UNVERIFIABLE-EVIDENCE",
            severity: unverifiable_severity(config.strict_provenance),
            trajectory_id: traj.id,
            location: make_citation_loc(turn_pos, cit_pos, ref_pos),
            message: unverifiable_message(
              AmbiguousDuplicateCallId,
              config.strict_provenance,
            ),
          })
          continue
        }
        match call_index.get(cid) {
          None => {
            failed_citations = failed_citations + 1
            match citation_results_out {
              Some(out) =>
                out.push({
                  turn_pos,
                  citation_pos: cit_pos,
                  call_pos: ref_pos,
                  status: Failed("R08-ORPHAN-ANSWER-REF"),
                  skew_ms: 0L,
                })
              None => ()
            }
            let _ = emit_finding({
              rule_id: "R08-ORPHAN-ANSWER-REF",
              severity: P0Critical,
              trajectory_id: traj.id,
              location: make_citation_loc(turn_pos, cit_pos, ref_pos),
              message: "Answer citation references a non-existent call_id",
            })
          }
          Some(ic) =>
            match (turn_ms, ic.avail_ms) {
              (None, _) => {
                unverifiable_citations = unverifiable_citations + 1
                match citation_results_out {
                  Some(out) =>
                    out.push({
                      turn_pos,
                      citation_pos: cit_pos,
                      call_pos: ref_pos,
                      status: Unverifiable(MissingAnswerTimestamp),
                      skew_ms: 0L,
                    })
                  None => ()
                }
                let fidx = emit_finding({
                  rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                  severity: unverifiable_severity(config.strict_provenance),
                  trajectory_id: traj.id,
                  location: make_citation_loc(turn_pos, cit_pos, ref_pos),
                  message: unverifiable_message(
                    MissingAnswerTimestamp,
                    config.strict_provenance,
                  ),
                })
                on_citation_edge(
                  cid, turn_pos, cit_pos, ref_pos, edge_kind_unverifiable, fidx,
                  -1,
                )
              }
              (Some(_), None) => {
                let reason = if ic.execution_mode is Async &&
                  ic.delivered_at == "" {
                  MissingDeliveryTimestamp
                } else {
                  MissingCallTimestamp
                }
                unverifiable_citations = unverifiable_citations + 1
                match citation_results_out {
                  Some(out) =>
                    out.push({
                      turn_pos,
                      citation_pos: cit_pos,
                      call_pos: ref_pos,
                      status: Unverifiable(reason),
                      skew_ms: 0L,
                    })
                  None => ()
                }
                let fidx = emit_finding({
                  rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                  severity: unverifiable_severity(config.strict_provenance),
                  trajectory_id: traj.id,
                  location: make_citation_loc(turn_pos, cit_pos, ref_pos),
                  message: unverifiable_message(
                    reason,
                    config.strict_provenance,
                  ),
                })
                on_citation_edge(
                  cid, turn_pos, cit_pos, ref_pos, edge_kind_unverifiable, fidx,
                  -1,
                )
              }
              (Some(t_ans), Some(t_avail)) => {
                let delta = t_avail.ceil_delta(t_ans)
                if delta > skew {
                  failed_citations = failed_citations + 1
                  match citation_results_out {
                    Some(out) =>
                      out.push({
                        turn_pos,
                        citation_pos: cit_pos,
                        call_pos: ref_pos,
                        status: Failed("R08-FUTURE-EVIDENCE"),
                        skew_ms: delta,
                      })
                    None => ()
                  }
                  let fidx = emit_finding({
                    rule_id: "R08-FUTURE-EVIDENCE",
                    severity: P0Critical,
                    trajectory_id: traj.id,
                    location: make_citation_loc(turn_pos, cit_pos, ref_pos),
                    message: "Future evidence violation: cited call (turn " +
                    ic.turn_pos.to_string() +
                    ") became available " +
                    t_avail.delay_label(t_ans) +
                    " ms after assistant turn " +
                    turn_pos.to_string() +
                    " timestamp",
                  })
                  on_citation_edge(
                    cid, turn_pos, cit_pos, ref_pos, edge_kind_failed_future, fidx,
                    -1,
                  )
                } else if !(ic.execution_mode is Async) &&
                  ic.turn_pos > turn_pos {
                  failed_citations = failed_citations + 1
                  match citation_results_out {
                    Some(out) =>
                      out.push({
                        turn_pos,
                        citation_pos: cit_pos,
                        call_pos: ref_pos,
                        status: Failed("R08-FUTURE-EVIDENCE"),
                        skew_ms: delta,
                      })
                    None => ()
                  }
                  let fidx = emit_finding({
                    rule_id: "R08-FUTURE-EVIDENCE",
                    severity: P0Critical,
                    trajectory_id: traj.id,
                    location: make_citation_loc(turn_pos, cit_pos, ref_pos),
                    message: "Future evidence violation: sync tool call resides in later turn " +
                    ic.turn_pos.to_string() +
                    " than assistant turn " +
                    turn_pos.to_string(),
                  })
                  on_citation_edge(
                    cid, turn_pos, cit_pos, ref_pos, edge_kind_failed_future, fidx,
                    -1,
                  )
                } else if ic.lifecycle_invalid {
                  // Lifecycle violation already emitted at Pass 1; do not count citation as verified.
                  failed_citations = failed_citations + 1
                  match citation_results_out {
                    Some(out) =>
                      out.push({
                        turn_pos,
                        citation_pos: cit_pos,
                        call_pos: ref_pos,
                        status: Failed("R08-INVALID-ASYNC-LIFECYCLE"),
                        skew_ms: 0L,
                      })
                    None => ()
                  }
                  on_citation_edge(
                    cid, turn_pos, cit_pos, ref_pos, edge_kind_failed_lifecycle,
                    -1, -1,
                  )
                } else {
                  let mut skew_flag : Int32 = 0
                  let mut skew_fidx : Int32 = -1
                  if delta > 0L {
                    skew_flag = edge_flag_has_skew
                    clock_skew_tolerated_count = clock_skew_tolerated_count + 1
                    skew_fidx = emit_finding({
                      rule_id: "R08-CLOCK-SKEW-TOLERATED",
                      severity: P2Info,
                      trajectory_id: traj.id,
                      location: make_citation_loc(turn_pos, cit_pos, ref_pos),
                      message: "Cited call timestamp trails answer by " +
                      t_avail.delay_label(t_ans) +
                      " ms (within configured clock skew tolerance)",
                    })
                  }
                  if cit.role is NegativeEvidence || ic.is_valid_success {
                    verified_citations = verified_citations + 1
                    match citation_results_out {
                      Some(out) =>
                        out.push({
                          turn_pos,
                          citation_pos: cit_pos,
                          call_pos: ref_pos,
                          status: Verified,
                          skew_ms: if delta > 0L {
                            delta
                          } else {
                            0L
                          },
                        })
                      None => ()
                    }
                    on_citation_edge(
                      cid,
                      turn_pos,
                      cit_pos,
                      ref_pos,
                      edge_kind_verified | skew_flag,
                      -1,
                      skew_fidx,
                    )
                  } else {
                    // Failed / Partial / invalid-body call cited as Supporting evidence
                    let mut recovered_before_answer = false
                    match recovery_memo.get(cid) {
                      Some(Some(rec_avail)) =>
                        if rec_avail.ceil_delta(t_ans) <= skew {
                          recovered_before_answer = true
                        }
                      _ => ()
                    }
                    if !recovered_before_answer && ic.call.url != "" {
                      match ic.finish_ms {
                        Some(f_end) => {
                          let bkey = ic.call.tool_name +
                            "\u{0000}" +
                            ic.call.url
                          match
                            (
                              sorted_buckets.get(bkey),
                              suffix_min_avail.get(bkey),
                            ) {
                            (Some(bucket), Some(smin)) => {
                              let idx = lower_bound_start(bucket, f_end)
                              if idx < smin.length() &&
                                smin[idx].ceil_delta(t_ans) <= skew {
                                recovered_before_answer = true
                              }
                            }
                            _ => ()
                          }
                        }
                        None => ()
                      }
                    }
                    if recovered_before_answer {
                      failed_citations = failed_citations + 1
                      match citation_results_out {
                        Some(out) =>
                          out.push({
                            turn_pos,
                            citation_pos: cit_pos,
                            call_pos: ref_pos,
                            status: Failed("R08-STALE-FAILED-REF"),
                            skew_ms: 0L,
                          })
                        None => ()
                      }
                      let fidx = emit_finding({
                        rule_id: "R08-STALE-FAILED-REF",
                        severity: P1Warning,
                        trajectory_id: traj.id,
                        location: make_citation_loc(turn_pos, cit_pos, ref_pos),
                        message: "Supporting citation points to a failed call that was recovered by a later valid retry before this answer; bind citation to the successful retry",
                      })
                      on_citation_edge(
                        cid,
                        turn_pos,
                        cit_pos,
                        ref_pos,
                        edge_kind_failed_stale | skew_flag,
                        fidx,
                        skew_fidx,
                      )
                    } else {
                      let has_ambiguous_candidate = ic.call.url == "" &&
                        !retry_children.contains(cid) &&
                        (match
                          max_success_avail_by_tool.get(ic.call.tool_name) {
                          Some(max_av) =>
                            match ic.finish_ms {
                              Some(f_end) => max_av >= f_end
                              None => false
                            }
                          None => false
                        })
                      if has_ambiguous_candidate {
                        unverifiable_citations = unverifiable_citations + 1
                        match citation_results_out {
                          Some(out) =>
                            out.push({
                              turn_pos,
                              citation_pos: cit_pos,
                              call_pos: ref_pos,
                              status: Unverifiable(AmbiguousRetryTarget),
                              skew_ms: 0L,
                            })
                          None => ()
                        }
                        let fidx = emit_finding({
                          rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                          severity: unverifiable_severity(
                            config.strict_provenance,
                          ),
                          trajectory_id: traj.id,
                          location: make_citation_loc(
                            turn_pos, cit_pos, ref_pos,
                          ),
                          message: unverifiable_message(
                            AmbiguousRetryTarget,
                            config.strict_provenance,
                          ),
                        })
                        on_citation_edge(
                          cid,
                          turn_pos,
                          cit_pos,
                          ref_pos,
                          edge_kind_unverifiable | skew_flag,
                          fidx,
                          skew_fidx,
                        )
                      } else {
                        failed_citations = failed_citations + 1
                        match citation_results_out {
                          Some(out) =>
                            out.push({
                              turn_pos,
                              citation_pos: cit_pos,
                              call_pos: ref_pos,
                              status: Failed("R08-FAILED-EVIDENCE"),
                              skew_ms: 0L,
                            })
                          None => ()
                        }
                        let fidx = emit_finding({
                          rule_id: "R08-FAILED-EVIDENCE",
                          severity: P0Critical,
                          trajectory_id: traj.id,
                          location: make_citation_loc(
                            turn_pos, cit_pos, ref_pos,
                          ),
                          message: "Supporting citation references a failed, partial, or invalid-body call with no valid recovery before the answer",
                        })
                        on_citation_edge(
                          cid,
                          turn_pos,
                          cit_pos,
                          ref_pos,
                          edge_kind_failed_body | skew_flag,
                          fidx,
                          skew_fidx,
                        )
                      }
                    }
                  }
                }
              }
            }
        }
      }
    }
  }

  {
    total_assistant_turns,
    turns_with_citations,
    turns_missing_citations,
    total_citations,
    verified_citations,
    unverifiable_citations,
    failed_citations,
    clock_skew_tolerated_count,
  }
}

///|
/// Run full base audit (R00-R07) plus answer-level evidence provenance verification (R08-*).
pub fn audit_provenance_trajectories(
  items : Array[ProvenanceTrajectory],
  config~ : ProvenanceConfig = ProvenanceConfig::default(),
) -> ProvenanceAuditReport {
  let base_trajs : Array[Trajectory] = []
  let async_calls_by_traj : Map[Int32, Map[String, Bool]] = Map([])
  let parallel_groups_by_traj : Map[Int32, Map[String, String]] = Map([])

  for ti = 0; ti < items.length(); ti = ti + 1 {
    let pt = items[ti]
    base_trajs.push(pt.trajectory)
    let amap : Map[String, Bool] = Map([])
    let pmap : Map[String, String] = Map([])
    for mi = 0; mi < pt.provenance.call_meta.length(); mi = mi + 1 {
      let cm = pt.provenance.call_meta[mi]
      if cm.execution_mode is Async {
        amap.set(cm.call_id, true)
      }
      if cm.parallel_group != "" {
        pmap.set(cm.call_id, cm.parallel_group)
      }
    }
    async_calls_by_traj.set(ti, amap)
    parallel_groups_by_traj.set(ti, pmap)
  }

  let base = audit_trajectories_with_options(
    base_trajs,
    config.base,
    async_calls_by_traj,
    parallel_groups_by_traj,
    config.allow_parallel_calls,
  )

  let call_seen_global : Map[String, Bool] = Map([])
  let dup_call_global : Map[String, Bool] = Map([])
  for ti = 0; ti < items.length(); ti = ti + 1 {
    let traj = items[ti].trajectory
    for k = 0; k < traj.turns.length(); k = k + 1 {
      let turn = traj.turns[k]
      for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
        let cid = turn.tool_calls[ci].call_id
        if call_seen_global.contains(cid) {
          dup_call_global.set(cid, true)
        } else {
          call_seen_global.set(cid, true)
        }
      }
    }
  }

  // Group base findings by trajectory index (preserving exact order)
  let base_by_traj : Map[String, Array[Finding]] = Map([])
  let dataset_base_findings : Array[Finding] = []
  for i = 0; i < base.findings.length(); i = i + 1 {
    let f = base.findings[i]
    if f.trajectory_id == "dataset" {
      dataset_base_findings.push(f)
    } else {
      match base_by_traj.get(f.trajectory_id) {
        Some(arr) => arr.push(f)
        None => base_by_traj.set(f.trajectory_id, [f])
      }
    }
  }
  let base_consumed_tid : Map[String, Bool] = Map([])

  let combined : Array[Finding] = []
  let emit_finding = fn(f : Finding) -> Int32 {
    if is_rule_ignored(config.base.ignored_rules, f.rule_id) {
      return -3
    }
    combined.push(f)
    combined.length() - 1
  }
  for i = 0; i < dataset_base_findings.length(); i = i + 1 {
    let _ = emit_finding(dataset_base_findings[i])
  }

  let citation_results : Array[CitationAuditResult] = []
  let mut total_assistant_turns = 0
  let mut turns_with_citations = 0
  let mut turns_missing_citations = 0
  let mut total_citations = 0
  let mut verified_citations = 0
  let mut unverifiable_citations = 0
  let mut failed_citations = 0
  let mut clock_skew_tolerated_count = 0

  for ti = 0; ti < items.length(); ti = ti + 1 {
    let pt = items[ti]
    let tid = pt.trajectory.id
    let t_base : Array[Finding] = if base_consumed_tid.contains(tid) {
      []
    } else {
      base_consumed_tid.set(tid, true)
      match base_by_traj.get(tid) {
        Some(arr) => arr
        None => []
      }
    }
    let sc = audit_single_trajectory_provenance(
      pt,
      config,
      t_base,
      fn(cid) { dup_call_global.contains(cid) },
      Some(citation_results),
      emit_finding,
      fn(_cid, _tp, _cp, _kp, _kind, _fidx, _sfidx) { () },
    )
    total_assistant_turns = total_assistant_turns + sc.total_assistant_turns
    turns_with_citations = turns_with_citations + sc.turns_with_citations
    turns_missing_citations = turns_missing_citations +
      sc.turns_missing_citations
    total_citations = total_citations + sc.total_citations
    verified_citations = verified_citations + sc.verified_citations
    unverifiable_citations = unverifiable_citations + sc.unverifiable_citations
    failed_citations = failed_citations + sc.failed_citations
    clock_skew_tolerated_count = clock_skew_tolerated_count +
      sc.clock_skew_tolerated_count
  }

  let mut p0 = 0
  let mut p1 = 0
  let mut p2 = 0
  for i = 0; i < combined.length(); i = i + 1 {
    match combined[i].severity {
      P0Critical => p0 = p0 + 1
      P1Warning => p1 = p1 + 1
      P2Info => p2 = p2 + 1
    }
  }
  let raw_score = 100 - p0 * 25 - p1 * 7 - p2 * 2
  let score = if raw_score < 0 { 0 } else { raw_score }
  let verdict = if p0 == 0 && score >= config.base.min_go_score {
    Go
  } else {
    Hold
  }

  {
    base,
    verdict,
    score,
    p0_count: p0,
    p1_count: p1,
    p2_count: p2,
    summary: {
      total_assistant_turns,
      turns_with_citations,
      turns_missing_citations,
      total_citations,
      verified_citations,
      unverifiable_citations,
      failed_citations,
      clock_skew_tolerated_count,
      not_applicable: total_assistant_turns == 0,
    },
    findings: combined,
    citation_results,
  }
}

///|
/// Per-row results from a single whole-batch provenance audit.
/// Keeps exact row indices even when two rows share `trajectory.id` or `call_id`.
pub(all) struct BatchRowProvenanceResult {
  row_idx : Int32
  verdict : Verdict
  findings : Array[Finding]
  citation_results : Array[CitationAuditResult]
}

///|
/// Run ONE whole-batch provenance audit and return both the aggregate report and
/// exact per-row `(findings, citation_results)` evaluated with global cross-row
/// duplicate `call_id` context.
pub fn audit_provenance_batch_detailed(
  items : Array[ProvenanceTrajectory],
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
) -> (ProvenanceAuditReport, Array[BatchRowProvenanceResult], Map[String, Bool]) {
  let base_trajs : Array[Trajectory] = []
  let async_calls_by_traj : Map[Int32, Map[String, Bool]] = Map([])
  let parallel_groups_by_traj : Map[Int32, Map[String, String]] = Map([])

  for ti = 0; ti < items.length(); ti = ti + 1 {
    let pt = items[ti]
    base_trajs.push(pt.trajectory)
    let amap : Map[String, Bool] = Map([])
    let pmap : Map[String, String] = Map([])
    for mi = 0; mi < pt.provenance.call_meta.length(); mi = mi + 1 {
      let cm = pt.provenance.call_meta[mi]
      if cm.execution_mode is Async {
        amap.set(cm.call_id, true)
      }
      if cm.parallel_group != "" {
        pmap.set(cm.call_id, cm.parallel_group)
      }
    }
    async_calls_by_traj.set(ti, amap)
    parallel_groups_by_traj.set(ti, pmap)
  }

  let base = audit_trajectories_with_options(
    base_trajs,
    config.base,
    async_calls_by_traj,
    parallel_groups_by_traj,
    config.allow_parallel_calls,
  )

  let call_seen_global : Map[String, Bool] = Map([])
  let dup_call_global : Map[String, Bool] = Map([])
  for ti = 0; ti < items.length(); ti = ti + 1 {
    let traj = items[ti].trajectory
    for k = 0; k < traj.turns.length(); k = k + 1 {
      let turn = traj.turns[k]
      for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
        let cid = turn.tool_calls[ci].call_id
        if call_seen_global.contains(cid) {
          dup_call_global.set(cid, true)
        } else {
          call_seen_global.set(cid, true)
        }
      }
    }
  }

  let base_by_traj : Map[String, Array[Finding]] = Map([])
  let dataset_base_findings : Array[Finding] = []
  for i = 0; i < base.findings.length(); i = i + 1 {
    let f = base.findings[i]
    if f.trajectory_id == "dataset" {
      dataset_base_findings.push(f)
    } else {
      match base_by_traj.get(f.trajectory_id) {
        Some(arr) => arr.push(f)
        None => base_by_traj.set(f.trajectory_id, [f])
      }
    }
  }
  let base_consumed_tid : Map[String, Bool] = Map([])

  let combined : Array[Finding] = []
  let emit_global = fn(f : Finding) -> Int32 {
    if is_rule_ignored(config.base.ignored_rules, f.rule_id) {
      return -3
    }
    combined.push(f)
    combined.length() - 1
  }
  for i = 0; i < dataset_base_findings.length(); i = i + 1 {
    let _ = emit_global(dataset_base_findings[i])
  }

  let all_citations : Array[CitationAuditResult] = []
  let per_row : Array[BatchRowProvenanceResult] = []
  let mut total_assistant_turns = 0
  let mut turns_with_citations = 0
  let mut turns_missing_citations = 0
  let mut total_citations = 0
  let mut verified_citations = 0
  let mut unverifiable_citations = 0
  let mut failed_citations = 0
  let mut clock_skew_tolerated_count = 0

  for ti = 0; ti < items.length(); ti = ti + 1 {
    let pt = items[ti]
    let tid = pt.trajectory.id
    let t_base : Array[Finding] = if base_consumed_tid.contains(tid) {
      []
    } else {
      base_consumed_tid.set(tid, true)
      match base_by_traj.get(tid) {
        Some(arr) => arr
        None => []
      }
    }
    let row_findings : Array[Finding] = []
    let row_citations : Array[CitationAuditResult] = []
    let emit_row = fn(f : Finding) -> Int32 {
      if is_rule_ignored(config.base.ignored_rules, f.rule_id) {
        return -3
      }
      row_findings.push(f)
      combined.push(f)
      combined.length() - 1
    }
    let sc = audit_single_trajectory_provenance(
      pt,
      config,
      t_base,
      fn(cid) { dup_call_global.contains(cid) },
      Some(row_citations),
      emit_row,
      fn(_cid, _tp, _cp, _kp, _kind, _fidx, _sfidx) { () },
    )
    for cr in row_citations {
      all_citations.push(cr)
    }
    let mut rp0 = 0
    for f in row_findings {
      if f.severity is P0Critical {
        rp0 = rp0 + 1
      }
    }
    per_row.push({
      row_idx: ti,
      verdict: if rp0 == 0 {
        Go
      } else {
        Hold
      },
      findings: row_findings,
      citation_results: row_citations,
    })
    total_assistant_turns = total_assistant_turns + sc.total_assistant_turns
    turns_with_citations = turns_with_citations + sc.turns_with_citations
    turns_missing_citations = turns_missing_citations +
      sc.turns_missing_citations
    total_citations = total_citations + sc.total_citations
    verified_citations = verified_citations + sc.verified_citations
    unverifiable_citations = unverifiable_citations + sc.unverifiable_citations
    failed_citations = failed_citations + sc.failed_citations
    clock_skew_tolerated_count = clock_skew_tolerated_count +
      sc.clock_skew_tolerated_count
  }

  let mut p0 = 0
  let mut p1 = 0
  let mut p2 = 0
  for i = 0; i < combined.length(); i = i + 1 {
    match combined[i].severity {
      P0Critical => p0 = p0 + 1
      P1Warning => p1 = p1 + 1
      P2Info => p2 = p2 + 1
    }
  }
  let raw_score = 100 - p0 * 25 - p1 * 7 - p2 * 2
  let score = if raw_score < 0 { 0 } else { raw_score }
  let verdict = if p0 == 0 && score >= config.base.min_go_score {
    Go
  } else {
    Hold
  }
  let report : ProvenanceAuditReport = {
    base,
    verdict,
    score,
    p0_count: p0,
    p1_count: p1,
    p2_count: p2,
    summary: {
      total_assistant_turns,
      turns_with_citations,
      turns_missing_citations,
      total_citations,
      verified_citations,
      unverifiable_citations,
      failed_citations,
      clock_skew_tolerated_count,
      not_applicable: total_assistant_turns == 0,
    },
    findings: combined,
    citation_results: all_citations,
  }
  (report, per_row, dup_call_global)
}

///|
/// Convenience entry point: parse JSONL with optional provenance fields and audit in one call.
pub fn audit_provenance_jsonl(
  jsonl : String,
  config~ : ProvenanceConfig = ProvenanceConfig::default(),
) -> Result[ProvenanceAuditReport, String] {
  match parse_provenance_jsonl(jsonl) {
    Ok(items) => Ok(audit_provenance_trajectories(items, config~))
    Err(e) => Err(e)
  }
}

///|
/// Render a non-echoing Markdown report including explicit answer-level provenance coverage.
pub fn render_provenance_markdown(report : ProvenanceAuditReport) -> String {
  let buf = StringBuilder()
  let verdict_str = match report.verdict {
    Go => "GO (PASS)"
    Hold => "HOLD (BLOCKED)"
  }
  let s = report.summary
  buf.write_string("# TrajectLint Provenance Audit Report\n\n")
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
    "- **Provenance Coverage**: assistant_turns=" +
    s.total_assistant_turns.to_string() +
    " (with_citations=" +
    s.turns_with_citations.to_string() +
    ", missing_citations=" +
    s.turns_missing_citations.to_string() +
    "), citations=" +
    s.total_citations.to_string() +
    " (verified=" +
    s.verified_citations.to_string() +
    ", unverifiable=" +
    s.unverifiable_citations.to_string() +
    ", failed=" +
    s.failed_citations.to_string() +
    ", clock_skew_tolerated=" +
    s.clock_skew_tolerated_count.to_string() +
    ", not_applicable=" +
    s.not_applicable.to_string() +
    ")\n",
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
fn render_rule_counts_json(rule_counts : Map[String, Int32]) -> String {
  let keys : Array[String] = []
  for kv in rule_counts.iter() {
    if kv.1 > 0 {
      keys.push(kv.0)
    }
  }
  keys.sort()
  let buf = StringBuilder()
  buf.write_char('{')
  for i = 0; i < keys.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    let k = keys[i]
    let v = match rule_counts.get(k) {
      Some(n) => n
      None => 0
    }
    buf.write_string("\"" + escape_json_str(k) + "\":" + v.to_string())
  }
  buf.write_char('}')
  buf.to_string()
}

///|
/// Render a structured, non-echoing RFC 8259 JSON report with pre-truncation `rule_counts`
/// and optional `truncated_findings` count.
pub fn render_provenance_json_with_rule_counts(
  report : ProvenanceAuditReport,
  rule_counts : Map[String, Int32],
  truncated_findings : Int32,
) -> String {
  let buf = StringBuilder()
  let verdict_str = match report.verdict {
    Go => "GO"
    Hold => "HOLD"
  }
  let s = report.summary
  buf.write_string("{")
  buf.write_string("\"verdict\":\"" + verdict_str + "\",")
  buf.write_string("\"score\":" + report.score.to_string() + ",")
  buf.write_string("\"p0_count\":" + report.p0_count.to_string() + ",")
  buf.write_string("\"p1_count\":" + report.p1_count.to_string() + ",")
  buf.write_string("\"p2_count\":" + report.p2_count.to_string() + ",")
  buf.write_string(
    "\"total_trajectories\":" + report.base.total_trajectories.to_string() + ",",
  )
  buf.write_string(
    "\"total_calls\":" + report.base.total_calls.to_string() + ",",
  )
  buf.write_string(
    "\"unique_valid_docs\":" + report.base.unique_valid_docs.to_string() + ",",
  )
  buf.write_string(
    "\"valid_content_bytes\":" +
    report.base.valid_content_bytes.to_string() +
    ",",
  )
  buf.write_string("\"provenance\":{")
  buf.write_string(
    "\"total_assistant_turns\":" + s.total_assistant_turns.to_string() + ",",
  )
  buf.write_string(
    "\"turns_with_citations\":" + s.turns_with_citations.to_string() + ",",
  )
  buf.write_string(
    "\"turns_missing_citations\":" + s.turns_missing_citations.to_string() + ",",
  )
  buf.write_string("\"total_citations\":" + s.total_citations.to_string() + ",")
  buf.write_string(
    "\"verified_citations\":" + s.verified_citations.to_string() + ",",
  )
  buf.write_string(
    "\"unverifiable_citations\":" + s.unverifiable_citations.to_string() + ",",
  )
  buf.write_string(
    "\"failed_citations\":" + s.failed_citations.to_string() + ",",
  )
  buf.write_string(
    "\"clock_skew_tolerated_count\":" +
    s.clock_skew_tolerated_count.to_string() +
    ",",
  )
  buf.write_string("\"not_applicable\":" + s.not_applicable.to_string())
  buf.write_string("},")
  buf.write_string(
    "\"rule_counts\":" + render_rule_counts_json(rule_counts) + ",",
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
  buf.write_string("]")
  if truncated_findings > 0 {
    buf.write_string(
      ",\"truncated_findings\":" + truncated_findings.to_string(),
    )
  }
  buf.write_string("}")
  buf.to_string()
}

///|
/// Render a structured, non-echoing RFC 8259 JSON report for provenance audits.
pub fn render_provenance_json(report : ProvenanceAuditReport) -> String {
  let rc : Map[String, Int32] = Map([])
  for i = 0; i < report.findings.length(); i = i + 1 {
    let rid = report.findings[i].rule_id
    let prev = match rc.get(rid) {
      Some(n) => n
      None => 0
    }
    rc.set(rid, prev + 1)
  }
  render_provenance_json_with_rule_counts(report, rc, 0)
}
