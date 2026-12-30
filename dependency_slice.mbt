///|
/// Pure MoonBit backward dependency slicing & strict-schema JSON serialization
/// for minimal fault reproduction (`v0.3.0` engine).
/// Every serialized candidate preserves exact publishable schema rules so it can
/// be re-parsed and strictly re-audited without introducing synthetic format errors.

///|
/// Exact logical binding identifying the target violation inside one row so
/// minimization cannot substitute a different citation or fake a new error.
#derive(Eq, Debug)
pub struct LogicalTargetBinding {
  row_idx : Int32
  rule_id : String
  turn_index : Int32
  claim_id : String
  call_id : String
  baseline_error_counts : Map[String, Int32]
}

///|
fn call_status_to_wire(st : CallStatus) -> String {
  match st {
    Success => "success"
    Partial => "partial"
    Failed => "failed"
  }
}

///|
fn claim_role_to_wire(r : ClaimRole) -> String {
  match r {
    Supporting => "supporting"
    NegativeEvidence => "negative_evidence"
  }
}

///|
/// Serialize a `ProvenanceTrajectory` back to strict publishable JSON.
/// Omits optional empty fields (`execution_mode: Unspecified`, empty `delivered_at`,
/// empty `retry_of`, empty `parallel_group`, empty `error_snippet`, zero `http_status`)
/// so round-tripping through `parse_publishable_trajectory_json` always succeeds.
pub fn serialize_provenance_trajectory(pt : ProvenanceTrajectory) -> String {
  let call_meta_map : Map[String, CallProvenanceMeta] = Map([])
  for m in pt.provenance.call_meta {
    if m.call_id != "" {
      call_meta_map.set(m.call_id, m)
    }
  }
  let turn_cits_map : Map[Int32, Array[AnswerCitation]] = Map([])
  for tm in pt.provenance.turn_meta {
    turn_cits_map.set(tm.turn_index, tm.citations)
  }

  let buf = StringBuilder()
  buf.write_string("{\"id\":\"")
  buf.write_string(escape_json_str(pt.trajectory.id))
  buf.write_string("\",\"overall_status\":\"")
  buf.write_string(escape_json_str(pt.trajectory.overall_status))
  buf.write_string("\",\"unresolved_items\":[")
  for i = 0; i < pt.trajectory.unresolved_items.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_char('"')
    buf.write_string(escape_json_str(pt.trajectory.unresolved_items[i]))
    buf.write_char('"')
  }
  buf.write_string("],\"referenced_call_ids\":[")
  for i = 0; i < pt.trajectory.referenced_call_ids.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_char('"')
    buf.write_string(escape_json_str(pt.trajectory.referenced_call_ids[i]))
    buf.write_char('"')
  }
  buf.write_string("],\"turns\":[")
  let turns = pt.trajectory.turns
  for k = 0; k < turns.length(); k = k + 1 {
    if k > 0 {
      buf.write_char(',')
    }
    let t = turns[k]
    buf.write_string("{\"turn_index\":")
    buf.write_string(t.turn_index.to_string())
    buf.write_string(",\"role\":\"")
    buf.write_string(escape_json_str(t.role))
    buf.write_char('"')
    if t.timestamp != "" {
      buf.write_string(",\"timestamp\":\"")
      buf.write_string(escape_json_str(t.timestamp))
      buf.write_char('"')
    }
    buf.write_string(",\"content\":\"")
    buf.write_string(escape_json_str(t.content))
    buf.write_char('"')
    if t.role == "assistant" {
      match turn_cits_map.get(t.turn_index) {
        Some(cits) if !cits.is_empty() => {
          buf.write_string(",\"citations\":[")
          for ci = 0; ci < cits.length(); ci = ci + 1 {
            if ci > 0 {
              buf.write_char(',')
            }
            let c = cits[ci]
            buf.write_string("{\"claim_id\":\"")
            buf.write_string(escape_json_str(c.claim_id))
            buf.write_string("\",\"call_ids\":[")
            for j = 0; j < c.call_ids.length(); j = j + 1 {
              if j > 0 {
                buf.write_char(',')
              }
              buf.write_char('"')
              buf.write_string(escape_json_str(c.call_ids[j]))
              buf.write_char('"')
            }
            buf.write_string("],\"role\":\"")
            buf.write_string(claim_role_to_wire(c.role))
            buf.write_string("\"}")
          }
          buf.write_char(']')
        }
        _ => ()
      }
    }
    if !t.tool_calls.is_empty() {
      buf.write_string(",\"tool_calls\":[")
      for j = 0; j < t.tool_calls.length(); j = j + 1 {
        if j > 0 {
          buf.write_char(',')
        }
        let tc = t.tool_calls[j]
        buf.write_string("{\"call_id\":\"")
        buf.write_string(escape_json_str(tc.call_id))
        buf.write_string("\",\"tool_name\":\"")
        buf.write_string(escape_json_str(tc.tool_name))
        buf.write_char('"')
        if tc.url != "" {
          buf.write_string(",\"url\":\"")
          buf.write_string(escape_json_str(tc.url))
          buf.write_char('"')
        }
        buf.write_string(",\"status\":\"")
        buf.write_string(call_status_to_wire(tc.status))
        buf.write_char('"')
        if tc.started_at != "" {
          buf.write_string(",\"started_at\":\"")
          buf.write_string(escape_json_str(tc.started_at))
          buf.write_char('"')
        }
        if tc.finished_at != "" {
          buf.write_string(",\"finished_at\":\"")
          buf.write_string(escape_json_str(tc.finished_at))
          buf.write_char('"')
        }
        if tc.http_status > 0 {
          buf.write_string(",\"http_status\":")
          buf.write_string(tc.http_status.to_string())
        }
        if tc.content != "" {
          buf.write_string(",\"content\":\"")
          buf.write_string(escape_json_str(tc.content))
          buf.write_char('"')
        }
        if tc.error_snippet != "" {
          buf.write_string(",\"error_snippet\":\"")
          buf.write_string(escape_json_str(tc.error_snippet))
          buf.write_char('"')
        }
        if tc.reported_bytes > 0 {
          buf.write_string(",\"reported_bytes\":")
          buf.write_string(tc.reported_bytes.to_string())
        }
        match call_meta_map.get(tc.call_id) {
          Some(m) => {
            match m.execution_mode {
              Async => buf.write_string(",\"execution_mode\":\"async\"")
              Sync => buf.write_string(",\"execution_mode\":\"sync\"")
              Unspecified => ()
            }
            if m.delivered_at != "" {
              buf.write_string(",\"delivered_at\":\"")
              buf.write_string(escape_json_str(m.delivered_at))
              buf.write_char('"')
            }
            if m.retry_of != "" {
              buf.write_string(",\"retry_of\":\"")
              buf.write_string(escape_json_str(m.retry_of))
              buf.write_char('"')
            }
            if m.parallel_group != "" {
              buf.write_string(",\"parallel_group\":\"")
              buf.write_string(escape_json_str(m.parallel_group))
              buf.write_char('"')
            }
          }
          None => ()
        }
        buf.write_char('}')
      }
      buf.write_char(']')
    }
    buf.write_char('}')
  }
  buf.write_string("]}")
  buf.to_string()
}

///|
/// Reconstruct a `ProvenanceTrajectory` keeping only selected calls, turns, and
/// citations. Automatically updates `referenced_call_ids`, `call_meta`, and
/// `turn_meta` so no orphan references are introduced by slicing.
pub fn rebuild_sliced_trajectory(
  pt : ProvenanceTrajectory,
  keep_turns : Map[Int32, Bool],
  keep_calls : Map[String, Bool],
  keep_target_claim_only : Bool,
  target_turn_index : Int32,
  target_claim_id : String,
) -> ProvenanceTrajectory {
  let call_meta_map : Map[String, CallProvenanceMeta] = Map([])
  for m in pt.provenance.call_meta {
    if m.call_id != "" {
      call_meta_map.set(m.call_id, m)
    }
  }
  let turn_cits_map : Map[Int32, Array[AnswerCitation]] = Map([])
  for tm in pt.provenance.turn_meta {
    turn_cits_map.set(tm.turn_index, tm.citations)
  }

  let new_turns : Array[Turn] = []
  let new_turn_meta : Array[TurnProvenanceMeta] = []
  let new_call_meta : Array[CallProvenanceMeta] = []
  let new_call_meta_seen : Map[String, Bool] = Map([])
  let retained_call_ids : Map[String, Bool] = Map([])

  for t in pt.trajectory.turns {
    if !keep_turns.contains(t.turn_index) {
      continue
    }
    let new_calls : Array[ToolCall] = []
    for tc in t.tool_calls {
      if tc.call_id != "" && keep_calls.contains(tc.call_id) {
        new_calls.push(tc)
        retained_call_ids.set(tc.call_id, true)
        if !new_call_meta_seen.contains(tc.call_id) {
          match call_meta_map.get(tc.call_id) {
            Some(m) => {
              new_call_meta.push(m)
              new_call_meta_seen.set(tc.call_id, true)
            }
            None => ()
          }
        }
      }
    }
    let new_cits : Array[AnswerCitation] = []
    if t.role == "assistant" {
      match turn_cits_map.get(t.turn_index) {
        Some(cits) =>
          for c in cits {
            if keep_target_claim_only &&
              target_claim_id != "" &&
              t.turn_index == target_turn_index &&
              c.claim_id != target_claim_id {
              continue
            }
            // Keep citations that either match target or have all call_ids retained
            if t.turn_index == target_turn_index &&
              c.claim_id == target_claim_id {
              new_cits.push(c)
            } else {
              let mut all_ok = !c.call_ids.is_empty()
              for cid in c.call_ids {
                if !keep_calls.contains(cid) {
                  all_ok = false
                  break
                }
              }
              if all_ok {
                new_cits.push(c)
              }
            }
          }
        None => ()
      }
      if !new_cits.is_empty() {
        new_turn_meta.push({ turn_index: t.turn_index, citations: new_cits, })
      }
    }
    new_turns.push({ ..t, tool_calls: new_calls, })
  }

  let new_refs : Array[String] = []
  let ref_seen : Map[String, Bool] = Map([])
  for r in pt.trajectory.referenced_call_ids {
    if retained_call_ids.contains(r) && !ref_seen.contains(r) {
      new_refs.push(r)
      ref_seen.set(r, true)
    }
  }
  // Ensure every retained call is listed if originally referenced_call_ids was non-empty
  if !pt.trajectory.referenced_call_ids.is_empty() {
    for t in new_turns {
      for tc in t.tool_calls {
        if tc.call_id != "" && !ref_seen.contains(tc.call_id) {
          new_refs.push(tc.call_id)
          ref_seen.set(tc.call_id, true)
        }
      }
    }
  }

  {
    trajectory: {
      ..pt.trajectory,
      turns: new_turns,
      referenced_call_ids: new_refs,
    },
    provenance: {
      trajectory_id: pt.provenance.trajectory_id,
      call_meta: new_call_meta,
      turn_meta: new_turn_meta,
    },
  }
}

///|
/// Compute a backward dependency slice from `target` preserving:
/// - Target assistant turn and its target citation
/// - Transitive closure of cited `call_id`s and their `retry_of` ancestors
/// - Turns owning any retained tool call
/// - Earliest user anchor turn preceding the earliest retained assistant turn
/// - Parallel group siblings only when needed (omits unrelated parallel noise)
pub fn compute_backward_slice(
  pt : ProvenanceTrajectory,
  target : LogicalTargetBinding,
) -> ProvenanceTrajectory {
  let call_meta_map : Map[String, CallProvenanceMeta] = Map([])
  for m in pt.provenance.call_meta {
    if m.call_id != "" {
      call_meta_map.set(m.call_id, m)
    }
  }
  let call_owner_turn : Map[String, Int32] = Map([])
  for t in pt.trajectory.turns {
    for tc in t.tool_calls {
      if tc.call_id != "" {
        call_owner_turn.set(tc.call_id, t.turn_index)
      }
    }
  }

  let keep_turns : Map[Int32, Bool] = Map([])
  let keep_calls : Map[String, Bool] = Map([])
  let worklist : Array[String] = []

  if target.turn_index >= 0 {
    keep_turns.set(target.turn_index, true)
  }
  if target.call_id != "" && call_owner_turn.contains(target.call_id) {
    keep_calls.set(target.call_id, true)
    worklist.push(target.call_id)
  } else {
    // Fallback: seed with all call_ids referenced by target turn's citations
    for tm in pt.provenance.turn_meta {
      if tm.turn_index == target.turn_index {
        for c in tm.citations {
          if target.claim_id == "" || c.claim_id == target.claim_id {
            for cid in c.call_ids {
              if cid != "" && !keep_calls.contains(cid) {
                keep_calls.set(cid, true)
                worklist.push(cid)
              }
            }
          }
        }
      }
    }
  }

  // Transitive backward closure along `retry_of` chains
  let mut head = 0
  while head < worklist.length() {
    let cid = worklist[head]
    head = head + 1
    match call_owner_turn.get(cid) {
      Some(ti) => keep_turns.set(ti, true)
      None => ()
    }
    match call_meta_map.get(cid) {
      Some(m) =>
        if m.retry_of != "" &&
          call_owner_turn.contains(m.retry_of) &&
          !keep_calls.contains(m.retry_of) {
          keep_calls.set(m.retry_of, true)
          worklist.push(m.retry_of)
        }
      None => ()
    }
  }

  // Preserve earliest user anchor turn preceding any retained turn
  let mut earliest_kept_turn = 2147483647
  for kv in keep_turns.iter() {
    if kv.0 < earliest_kept_turn {
      earliest_kept_turn = kv.0
    }
  }
  for t in pt.trajectory.turns {
    if t.role == "user" && t.turn_index <= earliest_kept_turn {
      keep_turns.set(t.turn_index, true)
      break
    }
  }

  rebuild_sliced_trajectory(
    pt,
    keep_turns,
    keep_calls,
    target.claim_id != "",
    target.turn_index,
    target.claim_id,
  )
}

///|
/// Deep-redact all free-text fields (`content`, `url`, `error_snippet`,
/// `unresolved_items`) of a trajectory strictly for safe reproducer export.
pub fn redact_provenance_trajectory(
  pt : ProvenanceTrajectory,
) -> ProvenanceTrajectory {
  let clean_unresolved : Array[String] = []
  for u in pt.trajectory.unresolved_items {
    clean_unresolved.push(redact_sensitive(u))
  }
  let clean_turns : Array[Turn] = []
  for t in pt.trajectory.turns {
    let clean_calls : Array[ToolCall] = []
    for tc in t.tool_calls {
      let clean_content = redact_sensitive(tc.content)
      let new_reported = if tc.reported_bytes > 0 && clean_content != tc.content {
        utf8_byte_len(clean_content)
      } else {
        tc.reported_bytes
      }
      clean_calls.push({
        ..tc,
        url: redact_sensitive(tc.url),
        content: clean_content,
        error_snippet: redact_sensitive(tc.error_snippet),
        reported_bytes: new_reported,
      })
    }
    clean_turns.push({
      ..t,
      content: redact_sensitive(t.content),
      tool_calls: clean_calls,
    })
  }
  {
    trajectory: {
      ..pt.trajectory,
      unresolved_items: clean_unresolved,
      turns: clean_turns,
    },
    provenance: pt.provenance,
  }
}
