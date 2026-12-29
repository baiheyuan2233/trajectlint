///|
/// Execution mode of a tool call for answer-level availability semantics.
#derive(Eq, Debug)
pub(all) enum CallExecutionMode {
  Sync
  Async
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
  start_ms : Int64?
  finish_ms : Int64?
  avail_ms : Int64?
  is_valid_success : Bool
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
/// Parse a single trajectory JSON string along with optional answer-level provenance fields.
/// Existing v0.2.0 JSON inputs without provenance fields parse cleanly with empty metadata.
pub fn parse_provenance_trajectory_json(
  input : String,
) -> Result[ProvenanceTrajectory, String] {
  let clean_input = strip_bom(input)
  let trajectory = match parse_trajectory_json(clean_input) {
    Ok(t) => t
    Err(e) => return Err(e)
  }
  let parsed = @json.parse(clean_input) catch {
    e => return Err("JSON parse error: " + e.to_string())
  }
  let call_meta : Array[CallProvenanceMeta] = []
  let turn_meta : Array[TurnProvenanceMeta] = []
  match parsed {
    Object(m) =>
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
                          let mode_str = match
                            get_str_strict(cm, "execution_mode", "sync") {
                            Ok(v) => v
                            Err(e) => return Err("tool_call " + e)
                          }
                          let execution_mode = match
                            parse_execution_mode(mode_str) {
                            Ok(em) => em
                            Err(e) => return Err("tool_call: " + e)
                          }
                          let delivered_at = match
                            get_str_strict(cm, "delivered_at", "") {
                            Ok(v) => v
                            Err(e) => return Err("tool_call " + e)
                          }
                          let retry_of = match
                            get_str_strict(cm, "retry_of", "") {
                            Ok(v) => v
                            Err(e) => return Err("tool_call " + e)
                          }
                          let parallel_group = match
                            get_str_strict(cm, "parallel_group", "") {
                            Ok(v) => v
                            Err(e) => return Err("tool_call " + e)
                          }
                          if !(execution_mode is Sync) ||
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
    _ => ()
  }
  Ok({
    trajectory,
    provenance: { trajectory_id: trajectory.id, call_meta, turn_meta, },
  })
}

///|
/// Parse multi-line JSONL with optional answer-level provenance fields (strips leading BOM).
pub fn parse_provenance_jsonl(
  jsonl : String,
) -> Result[Array[ProvenanceTrajectory], String] {
  let clean_jsonl = strip_bom(jsonl)
  let lines = clean_jsonl.split("\n").collect()
  let out : Array[ProvenanceTrajectory] = []
  for i = 0; i < lines.length(); i = i + 1 {
    let trimmed = lines[i].trim().to_owned()
    if trimmed == "" {
      continue
    }
    match parse_provenance_trajectory_json(trimmed) {
      Ok(pt) => out.push(pt)
      Err(e) => return Err("line " + (i + 1).to_string() + ": " + e)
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
  if has_truncation_marker(tc.content) || is_spa_or_challenge_shell(tc.content) {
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
          None => 0L
        }
        let sj = match src[j].start_ms {
          Some(v) => v
          None => 0L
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
fn lower_bound_start(bucket : Array[IndexedCall], target_ms : Int64) -> Int32 {
  let mut lo = 0
  let mut hi = bucket.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    let sm = match bucket[mid].start_ms {
      Some(v) => v
      None => 0L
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
  memo : Map[String, Int64?],
  visited : Map[String, Bool],
) -> Int64? {
  match memo.get(id) {
    Some(res) => return res
    None => ()
  }
  match (in_cycle.get(id), visited.get(id)) {
    (Some(true), _) | (_, Some(true)) => return None
    _ => ()
  }
  visited.set(id, true)
  let mut best : Int64? = None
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
    UnscopedLegacyRef =>
      "Trajectory-level reference is not bound to any specific assistant turn" +
      suffix
  }
}

///|
/// Run full base audit (R00-R07) plus answer-level evidence provenance verification (R08-*).
pub fn audit_provenance_trajectories(
  items : Array[ProvenanceTrajectory],
  config~ : ProvenanceConfig = ProvenanceConfig::default(),
) -> ProvenanceAuditReport {
  let skew = if config.max_clock_skew_ms < 0L {
    0L
  } else {
    config.max_clock_skew_ms
  }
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

  let prov_findings : Array[Finding] = []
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
    let traj = items[ti].trajectory
    let prov = items[ti].provenance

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

    // Pass 1: Index all calls, validate async lifecycle & retry_of edges
    let call_index : Map[String, IndexedCall] = Map([])
    let retry_parent : Map[String, String] = Map([])
    let retry_children : Map[String, Array[String]] = Map([])
    let success_buckets : Map[String, Array[IndexedCall]] = Map([])
    let max_success_avail_by_tool : Map[String, Int64] = Map([])
    let all_call_ids : Array[String] = []

    for k = 0; k < traj.turns.length(); k = k + 1 {
      let turn = traj.turns[k]
      let turn_pos = k + 1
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
          None => (Sync, "", "")
        }
        let start_ms : Int64? = match parse_iso8601_ms(tc.started_at) {
          Ok(ms) => Some(ms)
          Err(_) => None
        }
        let finish_ms : Int64? = match parse_iso8601_ms(tc.finished_at) {
          Ok(ms) => Some(ms)
          Err(_) => None
        }
        let avail_ms : Int64? = match execution_mode {
          Sync => finish_ms
          Async =>
            if delivered_at == "" {
              None
            } else {
              match (finish_ms, parse_iso8601_ms(delivered_at)) {
                (Some(f_ms), Ok(d_ms)) =>
                  if d_ms < f_ms {
                    prov_findings.push({
                      rule_id: "R08-INVALID-ASYNC-LIFECYCLE",
                      severity: P0Critical,
                      trajectory_id: traj.id,
                      location: cloc + ".delivered_at",
                      message: "Async tool call delivered_at is earlier than finished_at",
                    })
                    None
                  } else {
                    Some(d_ms)
                  }
                (_, Err(_)) => {
                  prov_findings.push({
                    rule_id: "R08-INVALID-ASYNC-LIFECYCLE",
                    severity: P0Critical,
                    trajectory_id: traj.id,
                    location: cloc + ".delivered_at",
                    message: "Async tool call has invalid ISO-8601 delivered_at timestamp",
                  })
                  None
                }
                (None, Ok(_)) => None
              }
            }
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
          execution_mode,
          delivered_at,
        }
        if !call_index.contains(tc.call_id) {
          call_index.set(tc.call_id, ic)
          all_call_ids.push(tc.call_id)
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

    // Validate retry_of existence, cycles (3-color DFS), and monotonic timestamps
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
            None =>
              prov_findings.push({
                rule_id: "R08-RETRY-CYCLE",
                severity: P0Critical,
                trajectory_id: traj.id,
                location: rloc,
                message: "retry_of references a non-existent call_id",
              })
            Some(parent_ic) =>
              if pid == cid {
                in_cycle.set(cid, true)
                prov_findings.push({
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
                  prov_findings.push({
                    rule_id: "R08-RETRY-CYCLE",
                    severity: P0Critical,
                    trajectory_id: traj.id,
                    location: rloc,
                    message: "retry_of chain contains a cycle",
                  })
                }
                match (ic.start_ms, parent_ic.finish_ms) {
                  (Some(rs), Some(pf)) =>
                    if rs < pf {
                      prov_findings.push({
                        rule_id: "R08-RETRY-CYCLE",
                        severity: P0Critical,
                        trajectory_id: traj.id,
                        location: rloc,
                        message: "Retry started_at precedes parent call finished_at",
                      })
                    }
                  _ => ()
                }
              }
          }
        }
        _ => ()
      }
    }

    // Memoize earliest explicit recovery avail_ms for DAG nodes (O(C))
    let recovery_memo : Map[String, Int64?] = Map([])
    let recovery_visiting : Map[String, Bool] = Map([])
    for ci = 0; ci < all_call_ids.length(); ci = ci + 1 {
      let cid = all_call_ids[ci]
      let _ = compute_earliest_recovery(
        cid, retry_children, call_index, in_cycle, recovery_memo, recovery_visiting,
      )
    }

    // Sort each (tool_name, url) success bucket & compute suffix minimum avail_ms (O(C log C))
    let sorted_buckets : Map[String, Array[IndexedCall]] = Map([])
    let suffix_min_avail : Map[String, Array[Int64]] = Map([])
    success_buckets.each(fn(bkey, raw_arr) {
      let sorted = sort_indexed_calls_by_start(raw_arr)
      let smin : Array[Int64] = Array::make(sorted.length(), 0L)
      let mut i = sorted.length() - 1
      while i >= 0 {
        let cur_av = match sorted[i].avail_ms {
          Some(v) => v
          None => 0L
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

    // Pass 2: Verify every assistant turn's answer-level citations (O(T + R log C) worst case)
    for k = 0; k < traj.turns.length(); k = k + 1 {
      let turn = traj.turns[k]
      if turn.role != "assistant" {
        continue
      }
      let turn_pos = k + 1
      total_assistant_turns = total_assistant_turns + 1
      let turn_ms : Int64? = match parse_iso8601_ms(turn.timestamp) {
        Ok(ms) => Some(ms)
        Err(_) => None
      }
      let citations = match turn_meta_map.get(turn.turn_index) {
        Some(arr) => arr
        None => []
      }
      if citations.length() == 0 {
        turns_missing_citations = turns_missing_citations + 1
        prov_findings.push({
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
          citation_results.push({
            turn_pos,
            citation_pos: cit_pos,
            call_pos: 0,
            status: Unverifiable(MissingAnswerCitations),
            skew_ms: 0L,
          })
          prov_findings.push({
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
          let cloc = "turn[" +
            turn_pos.to_string() +
            "].citations[" +
            cit_pos.to_string() +
            "].call[" +
            ref_pos.to_string() +
            "]"
          total_citations = total_citations + 1
          match call_index.get(cid) {
            None => {
              failed_citations = failed_citations + 1
              citation_results.push({
                turn_pos,
                citation_pos: cit_pos,
                call_pos: ref_pos,
                status: Failed("R08-ORPHAN-ANSWER-REF"),
                skew_ms: 0L,
              })
              prov_findings.push({
                rule_id: "R08-ORPHAN-ANSWER-REF",
                severity: P0Critical,
                trajectory_id: traj.id,
                location: cloc,
                message: "Answer citation references a non-existent call_id",
              })
            }
            Some(ic) =>
              match (turn_ms, ic.avail_ms) {
                (None, _) => {
                  unverifiable_citations = unverifiable_citations + 1
                  citation_results.push({
                    turn_pos,
                    citation_pos: cit_pos,
                    call_pos: ref_pos,
                    status: Unverifiable(MissingAnswerTimestamp),
                    skew_ms: 0L,
                  })
                  prov_findings.push({
                    rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                    severity: unverifiable_severity(config.strict_provenance),
                    trajectory_id: traj.id,
                    location: cloc,
                    message: unverifiable_message(
                      MissingAnswerTimestamp,
                      config.strict_provenance,
                    ),
                  })
                }
                (Some(_), None) => {
                  let reason = if ic.execution_mode is Async &&
                    ic.delivered_at == "" {
                    MissingDeliveryTimestamp
                  } else {
                    MissingCallTimestamp
                  }
                  unverifiable_citations = unverifiable_citations + 1
                  citation_results.push({
                    turn_pos,
                    citation_pos: cit_pos,
                    call_pos: ref_pos,
                    status: Unverifiable(reason),
                    skew_ms: 0L,
                  })
                  prov_findings.push({
                    rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                    severity: unverifiable_severity(config.strict_provenance),
                    trajectory_id: traj.id,
                    location: cloc,
                    message: unverifiable_message(
                      reason,
                      config.strict_provenance,
                    ),
                  })
                }
                (Some(t_ans), Some(t_avail)) => {
                  let delta = t_avail - t_ans
                  if delta > skew {
                    failed_citations = failed_citations + 1
                    citation_results.push({
                      turn_pos,
                      citation_pos: cit_pos,
                      call_pos: ref_pos,
                      status: Failed("R08-FUTURE-EVIDENCE"),
                      skew_ms: delta,
                    })
                    prov_findings.push({
                      rule_id: "R08-FUTURE-EVIDENCE",
                      severity: P0Critical,
                      trajectory_id: traj.id,
                      location: cloc,
                      message: "Future evidence violation: cited call (turn " +
                      ic.turn_pos.to_string() +
                      ") became available " +
                      delta.to_string() +
                      " ms after assistant turn " +
                      turn_pos.to_string() +
                      " timestamp",
                    })
                  } else if ic.execution_mode is Sync && ic.turn_pos > turn_pos {
                    failed_citations = failed_citations + 1
                    citation_results.push({
                      turn_pos,
                      citation_pos: cit_pos,
                      call_pos: ref_pos,
                      status: Failed("R08-FUTURE-EVIDENCE"),
                      skew_ms: delta,
                    })
                    prov_findings.push({
                      rule_id: "R08-FUTURE-EVIDENCE",
                      severity: P0Critical,
                      trajectory_id: traj.id,
                      location: cloc,
                      message: "Future evidence violation: sync tool call resides in later turn " +
                      ic.turn_pos.to_string() +
                      " than assistant turn " +
                      turn_pos.to_string(),
                    })
                  } else {
                    if delta > 0L {
                      clock_skew_tolerated_count = clock_skew_tolerated_count +
                        1
                      prov_findings.push({
                        rule_id: "R08-CLOCK-SKEW-TOLERATED",
                        severity: P2Info,
                        trajectory_id: traj.id,
                        location: cloc,
                        message: "Cited call timestamp trails answer by " +
                        delta.to_string() +
                        " ms (within configured clock skew tolerance)",
                      })
                    }
                    if cit.role is NegativeEvidence || ic.is_valid_success {
                      verified_citations = verified_citations + 1
                      citation_results.push({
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
                    } else {
                      // Failed / Partial / invalid-body call cited as Supporting evidence
                      let mut recovered_before_answer = false
                      match recovery_memo.get(cid) {
                        Some(Some(rec_avail)) =>
                          if rec_avail <= t_ans + skew {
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
                                  smin[idx] <= t_ans + skew {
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
                        citation_results.push({
                          turn_pos,
                          citation_pos: cit_pos,
                          call_pos: ref_pos,
                          status: Failed("R08-STALE-FAILED-REF"),
                          skew_ms: 0L,
                        })
                        prov_findings.push({
                          rule_id: "R08-STALE-FAILED-REF",
                          severity: P1Warning,
                          trajectory_id: traj.id,
                          location: cloc,
                          message: "Supporting citation points to a failed call that was recovered by a later valid retry before this answer; bind citation to the successful retry",
                        })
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
                          citation_results.push({
                            turn_pos,
                            citation_pos: cit_pos,
                            call_pos: ref_pos,
                            status: Unverifiable(AmbiguousRetryTarget),
                            skew_ms: 0L,
                          })
                          prov_findings.push({
                            rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                            severity: unverifiable_severity(
                              config.strict_provenance,
                            ),
                            trajectory_id: traj.id,
                            location: cloc,
                            message: unverifiable_message(
                              AmbiguousRetryTarget,
                              config.strict_provenance,
                            ),
                          })
                        } else {
                          failed_citations = failed_citations + 1
                          citation_results.push({
                            turn_pos,
                            citation_pos: cit_pos,
                            call_pos: ref_pos,
                            status: Failed("R08-FAILED-EVIDENCE"),
                            skew_ms: 0L,
                          })
                          prov_findings.push({
                            rule_id: "R08-FAILED-EVIDENCE",
                            severity: P0Critical,
                            trajectory_id: traj.id,
                            location: cloc,
                            message: "Supporting citation references a failed, partial, or invalid-body call with no valid recovery before the answer",
                          })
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
  }

  let combined : Array[Finding] = []
  for i = 0; i < base.findings.length(); i = i + 1 {
    combined.push(base.findings[i])
  }
  for i = 0; i < prov_findings.length(); i = i + 1 {
    let f = prov_findings[i]
    if !is_rule_ignored(config.base.ignored_rules, f.rule_id) {
      combined.push(f)
    }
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
    },
    findings: combined,
    citation_results,
  }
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
/// Render a structured, non-echoing RFC 8259 JSON report for provenance audits.
pub fn render_provenance_json(report : ProvenanceAuditReport) -> String {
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
    "\"clock_skew_tolerated_count\":" + s.clock_skew_tolerated_count.to_string(),
  )
  buf.write_string("},")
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
