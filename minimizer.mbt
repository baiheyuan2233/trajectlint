///|
/// Pure MoonBit minimal fault reproduction engine (v0.3 consistency fix):
/// - Audits the WHOLE batch ONCE with `audit_provenance_batch_detailed`
/// - NEVER invents a target violation by isolating a single row from a batch
///   with cross-row duplicate `call_id` ambiguity (e.g. `cross.jsonl`)
/// - Returns explicit `status: "target_absent"` (`target_preserved: false`)
///   when the target rule does not exist in the whole-batch audit
/// - Retains BOTH witness rows for cross-row duplicate conflicts (or returns
///   `status: "unsupported"` when multi-row reduction cannot preserve binding)
/// - Uses an EXACT structural cache key (no hash-collision reuse)
/// - Verifies strict 1-minimality before declaring `ddmin_1_minimal`
/// - NEVER falsely claims global optimality (`is_global_minimum_proven = false`)

///|
#derive(Eq, Debug, ToJson)
pub struct MinimizeReport {
  status : String
  target_rule : String
  target_coordinate : String
  seed : Int32
  original_rows : Int32
  original_turns : Int32
  original_calls : Int32
  original_bytes : Int32
  minimized_rows : Int32
  minimized_turns : Int32
  minimized_calls : Int32
  minimized_bytes : Int32
  call_reduction_bps : Int32
  turn_reduction_bps : Int32
  byte_reduction_bps : Int32
  reaudit_count : Int32
  cache_hits : Int32
  target_preserved : Bool
  logical_binding_preserved : Bool
  strict_schema_valid : Bool
  no_new_synthetic_errors : Bool
  optimality_class : String
  is_global_minimum_proven : Bool
  stages_applied : Array[String]
  trajectory_ref : String
}

///|
#derive(Eq, Debug, ToJson)
pub struct MinimizeReproEnvelope {
  report : MinimizeReport
  safe_to_write : Bool
  reason : String
  redacted_jsonl : String
}

///|
priv struct SemanticTarget {
  witness_rows : Array[Int32]
  primary_row_idx : Int32
  witness_row_id : String
  rule_id : String
  turn_pos : Int32
  turn_index : Int32
  citation_pos : Int32
  claim_id : String
  call_pos : Int32
  call_id : String
  is_cross_row_dup : Bool
  baseline_batch_counts : Map[String, Int32]
}

///|
priv struct MinStats {
  mut reaudits : Int32
  mut cache_hits : Int32
  cache : Map[String, Bool]
}

///|
fn count_calls(pt : ProvenanceTrajectory) -> Int32 {
  let mut total = 0
  for t in pt.trajectory.turns {
    total = total + t.tool_calls.length()
  }
  total
}

///|
fn count_batch_calls(items : Array[ProvenanceTrajectory]) -> Int32 {
  let mut total = 0
  for pt in items {
    total = total + count_calls(pt)
  }
  total
}

///|
fn count_batch_turns(items : Array[ProvenanceTrajectory]) -> Int32 {
  let mut total = 0
  for pt in items {
    total = total + pt.trajectory.turns.length()
  }
  total
}

///|
fn reduction_bps(orig : Int32, mini : Int32) -> Int32 {
  if orig <= 0 {
    return 0
  }
  let saved = if orig > mini { orig - mini } else { 0 }
  (saved.to_int64() * 10000L / orig.to_int64()).to_int()
}

///|
fn is_synthetic_error_rule(rule_id : String) -> Bool {
  rule_id.has_prefix("R00-") ||
  rule_id.has_prefix("R01-") ||
  rule_id.has_prefix("R02-") ||
  rule_id == "R08-ORPHAN-ANSWER-REF" ||
  rule_id == "R08-INVALID-ASYNC-LIFECYCLE" ||
  rule_id == "R08-RETRY-CYCLE" ||
  rule_id == "R08-INVALID-RETRY-TARGET" ||
  rule_id == "R08-UNVERIFIABLE-EVIDENCE"
}

///|
fn has_dangling_retry_ref(
  orig_known_calls : Map[String, Bool],
  candidate : ProvenanceTrajectory,
) -> Bool {
  let present : Map[String, Bool] = Map([])
  for t in candidate.trajectory.turns {
    for tc in t.tool_calls {
      if tc.call_id != "" {
        present.set(tc.call_id, true)
      }
    }
  }
  for m in candidate.provenance.call_meta {
    if m.retry_of != "" &&
      present.contains(m.call_id) &&
      orig_known_calls.contains(m.retry_of) &&
      !present.contains(m.retry_of) {
      return true
    }
  }
  false
}

///|
fn count_rule_map(report : ProvenanceAuditReport) -> Map[String, Int32] {
  let m : Map[String, Int32] = Map([])
  for f in report.findings {
    let prev = match m.get(f.rule_id) {
      Some(n) => n
      None => 0
    }
    m.set(f.rule_id, prev + 1)
  }
  m
}

///|
/// Exact canonical structural cache key (length-prefixed tokens, zero hash collisions).
fn exact_batch_cache_key(items : Array[ProvenanceTrajectory]) -> String {
  let buf = StringBuilder()
  buf.write_string(items.length().to_string())
  buf.write_char('|')
  for pt in items {
    buf.write_string(pt.trajectory.id.length().to_string())
    buf.write_char(':')
    buf.write_string(pt.trajectory.id)
    buf.write_char('{')
    for t in pt.trajectory.turns {
      buf.write_string(t.turn_index.to_string())
      buf.write_char('[')
      for tc in t.tool_calls {
        buf.write_string(tc.call_id.length().to_string())
        buf.write_char(':')
        buf.write_string(tc.call_id)
        buf.write_char(',')
      }
      buf.write_char(']')
    }
    for tm in pt.provenance.turn_meta {
      buf.write_string("M")
      buf.write_string(tm.turn_index.to_string())
      buf.write_char('(')
      for c in tm.citations {
        buf.write_string(c.claim_id.length().to_string())
        buf.write_char(':')
        buf.write_string(c.claim_id)
        buf.write_char('=')
        for cid in c.call_ids {
          buf.write_string(cid.length().to_string())
          buf.write_char(':')
          buf.write_string(cid)
          buf.write_char(';')
        }
      }
      buf.write_char(')')
    }
    buf.write_char('}')
  }
  buf.to_string()
}

///|
fn find_witness_rows_for_call(
  items : Array[ProvenanceTrajectory],
  call_id : String,
) -> Array[Int32] {
  let rows : Array[Int32] = []
  if call_id == "" {
    return rows
  }
  for i = 0; i < items.length(); i = i + 1 {
    let mut found = false
    for t in items[i].trajectory.turns {
      for tc in t.tool_calls {
        if tc.call_id == call_id {
          found = true
          break
        }
      }
      if found {
        break
      }
    }
    if found {
      rows.push(i)
    }
  }
  rows
}

///|
fn format_target_coord(t : SemanticTarget) -> String {
  let base = "row[" + (t.primary_row_idx + 1).to_string() + "]"
  if t.turn_pos <= 0 {
    return base
  }
  let mut out = base + ".turn[" + t.turn_pos.to_string() + "]"
  if t.citation_pos > 0 {
    out = out + ".citation[" + t.citation_pos.to_string() + "]"
  }
  if t.call_pos > 0 {
    out = out + ".call[" + t.call_pos.to_string() + "]"
  }
  out
}

///|
/// Build candidate target strictly from ONE whole-batch strict audit.
/// Returns `None` if `target_rule` does not exist in the batch report.
fn find_semantic_target_in_batch(
  items : Array[ProvenanceTrajectory],
  batch_report : ProvenanceAuditReport,
  per_row : Array[BatchRowProvenanceResult],
  dup_call_global : Map[String, Bool],
  target_rule : String,
  sel_row : Int32,
  sel_turn : Int32,
  sel_cit : Int32,
  sel_call : Int32,
) -> SemanticTarget? {
  if target_rule == "" ||
    sel_row < 0 ||
    sel_row > items.length() ||
    sel_turn < 0 ||
    sel_cit < 0 ||
    sel_call < 0 {
    return None
  }
  let base_counts = count_rule_map(batch_report)
  if !base_counts.contains(target_rule) {
    return None
  }

  // 1. Check citation-level matches first (preserves exact logical binding)
  for rr in per_row {
    if sel_row > 0 && rr.row_idx + 1 != sel_row {
      continue
    }
    let pt = items[rr.row_idx]
    for cr in rr.citation_results {
      if sel_turn > 0 && cr.turn_pos != sel_turn {
        continue
      }
      if sel_cit > 0 && cr.citation_pos != sel_cit {
        continue
      }
      if sel_call > 0 && cr.call_pos != sel_call {
        continue
      }
      let matched = match cr.status {
        Failed(rid) => rid == target_rule
        Unverifiable(_) => target_rule == "R08-UNVERIFIABLE-EVIDENCE"
        Verified => false
      }
      if !matched ||
        cr.turn_pos < 1 ||
        cr.turn_pos > pt.trajectory.turns.length() {
        continue
      }
      let turn = pt.trajectory.turns[cr.turn_pos - 1]
      let mut claim_id = ""
      let mut call_id = ""
      for tm in pt.provenance.turn_meta {
        if tm.turn_index == turn.turn_index &&
          cr.citation_pos >= 1 &&
          cr.citation_pos <= tm.citations.length() {
          let cit = tm.citations[cr.citation_pos - 1]
          claim_id = cit.claim_id
          if cr.call_pos >= 1 && cr.call_pos <= cit.call_ids.length() {
            call_id = cit.call_ids[cr.call_pos - 1]
          } else if !cit.call_ids.is_empty() {
            call_id = cit.call_ids[0]
          }
          break
        }
      }
      let mut is_cross = false
      let witness : Array[Int32] = [rr.row_idx]
      if call_id != "" && dup_call_global.contains(call_id) {
        let owners = find_witness_rows_for_call(items, call_id)
        if owners.length() > 1 {
          is_cross = true
          witness.clear()
          for w in owners {
            witness.push(w)
          }
        }
      }
      return Some({
        witness_rows: witness,
        primary_row_idx: rr.row_idx,
        witness_row_id: pt.trajectory.id,
        rule_id: target_rule,
        turn_pos: cr.turn_pos,
        turn_index: turn.turn_index,
        citation_pos: cr.citation_pos,
        claim_id,
        call_pos: cr.call_pos,
        call_id,
        is_cross_row_dup: is_cross,
        baseline_batch_counts: base_counts,
      })
    }
  }

  // 2. Fallback for non-citation rules ONLY when no citation coordinate was requested
  if sel_turn > 0 || sel_cit > 0 || sel_call > 0 {
    return None
  }
  if target_rule == "R02-DUP-CALL-ID" {
    let dup_candidates : Array[(Int32, String, Array[Int32])] = []
    for kv in dup_call_global.iter() {
      let dup_id = kv.0
      let owners = find_witness_rows_for_call(items, dup_id)
      if owners.is_empty() {
        continue
      }
      if sel_row > 0 && !owners.contains(sel_row - 1) {
        continue
      }
      dup_candidates.push((owners[0], dup_id, owners))
    }
    dup_candidates.sort_by(fn(a, b) {
      if a.0 == b.0 {
        a.1.lexical_compare(b.1)
      } else {
        a.0.compare(b.0)
      }
    })
    if dup_candidates.is_empty() {
      return None
    }
    let (_, dup_id, owners) = dup_candidates[0]
    let primary = if sel_row > 0 { sel_row - 1 } else { owners[0] }
    return Some({
      witness_rows: owners,
      primary_row_idx: primary,
      witness_row_id: items[primary].trajectory.id,
      rule_id: target_rule,
      turn_pos: 0,
      turn_index: -1,
      citation_pos: 0,
      claim_id: "",
      call_pos: 0,
      call_id: dup_id,
      is_cross_row_dup: owners.length() > 1,
      baseline_batch_counts: base_counts,
    })
  }

  for rr in per_row {
    if sel_row > 0 && rr.row_idx + 1 != sel_row {
      continue
    }
    for f in rr.findings {
      if f.rule_id == target_rule {
        let pt = items[rr.row_idx]
        let t_idx = if !pt.trajectory.turns.is_empty() {
          let mut found = pt.trajectory.turns[0].turn_index
          for t in pt.trajectory.turns {
            if t.role == "assistant" {
              found = t.turn_index
              break
            }
          }
          found
        } else {
          -1
        }
        return Some({
          witness_rows: [rr.row_idx],
          primary_row_idx: rr.row_idx,
          witness_row_id: pt.trajectory.id,
          rule_id: target_rule,
          turn_pos: 0,
          turn_index: t_idx,
          citation_pos: 0,
          claim_id: "",
          call_pos: 0,
          call_id: "",
          is_cross_row_dup: false,
          baseline_batch_counts: base_counts,
        })
      }
    }
  }
  None
}

///|
fn check_logical_binding_batch(
  items : Array[ProvenanceTrajectory],
  per_row : Array[BatchRowProvenanceResult],
  batch_report : ProvenanceAuditReport,
  target : SemanticTarget,
) -> Bool {
  if target.claim_id == "" && target.call_id == "" {
    return count_rule_map(batch_report).contains(target.rule_id)
  }
  if target.rule_id == "R02-DUP-CALL-ID" {
    let mut occ = 0
    for pt in items {
      for t in pt.trajectory.turns {
        for tc in t.tool_calls {
          if tc.call_id == target.call_id {
            occ = occ + 1
          }
        }
      }
    }
    return occ >= 2 && count_rule_map(batch_report).contains("R02-DUP-CALL-ID")
  }
  for rr in per_row {
    let pt = items[rr.row_idx]
    if pt.trajectory.id != target.witness_row_id {
      continue
    }
    for cr in rr.citation_results {
      let matched = match cr.status {
        Failed(rid) => rid == target.rule_id
        Unverifiable(_) => target.rule_id == "R08-UNVERIFIABLE-EVIDENCE"
        Verified => false
      }
      if !matched {
        continue
      }
      if cr.turn_pos < 1 || cr.turn_pos > pt.trajectory.turns.length() {
        continue
      }
      let turn = pt.trajectory.turns[cr.turn_pos - 1]
      if turn.turn_index != target.turn_index {
        continue
      }
      for tm in pt.provenance.turn_meta {
        if tm.turn_index == turn.turn_index &&
          cr.citation_pos >= 1 &&
          cr.citation_pos <= tm.citations.length() {
          let cit = tm.citations[cr.citation_pos - 1]
          if target.claim_id != "" && cit.claim_id != target.claim_id {
            continue
          }
          if target.call_id != "" {
            if cr.call_pos >= 1 && cr.call_pos <= cit.call_ids.length() {
              if cit.call_ids[cr.call_pos - 1] == target.call_id {
                return true
              }
            }
          } else {
            return true
          }
        }
      }
    }
  }
  false
}

///|
fn evaluate_batch_candidate(
  candidate_batch : Array[ProvenanceTrajectory],
  orig_known_calls : Map[String, Bool],
  target : SemanticTarget,
  stats : MinStats,
) -> (Bool, Bool, Bool, Bool) {
  let key = exact_batch_cache_key(candidate_batch)
  match stats.cache.get(key) {
    Some(ok) => {
      stats.cache_hits = stats.cache_hits + 1
      return (ok, ok, ok, ok)
    }
    None => ()
  }
  stats.reaudits = stats.reaudits + 1

  let reparsed : Array[ProvenanceTrajectory] = []
  for pt in candidate_batch {
    if has_dangling_retry_ref(orig_known_calls, pt) {
      stats.cache.set(key, false)
      return (false, false, true, false)
    }
    let wire = serialize_provenance_trajectory(pt)
    match parse_publishable_trajectory_json(wire) {
      Ok(p) => reparsed.push(p)
      Err(_) => {
        stats.cache.set(key, false)
        return (false, false, false, false)
      }
    }
  }

  let (rep, per_row, _) = audit_provenance_batch_detailed(
    reparsed,
    config=ProvenanceConfig::strict(),
  )
  let rc = count_rule_map(rep)
  let target_ok = rc.contains(target.rule_id)
  let binding_ok = if target_ok {
    check_logical_binding_batch(reparsed, per_row, rep, target)
  } else {
    false
  }
  let mut no_new_err = true
  for kv in rc.iter() {
    let rid = kv.0
    let cnt = kv.1
    if rid == target.rule_id || !is_synthetic_error_rule(rid) {
      continue
    }
    let base_cnt = match target.baseline_batch_counts.get(rid) {
      Some(b) => b
      None => 0
    }
    if cnt > base_cnt {
      no_new_err = false
      break
    }
  }
  let ok = target_ok && binding_ok && no_new_err
  stats.cache.set(key, ok)
  (target_ok, binding_ok, true, no_new_err)
}

///|
fn collect_all_turns(pt : ProvenanceTrajectory) -> Map[Int32, Bool] {
  let m : Map[Int32, Bool] = Map([])
  for t in pt.trajectory.turns {
    m.set(t.turn_index, true)
  }
  m
}

///|
fn collect_all_call_ids(pt : ProvenanceTrajectory) -> Array[String] {
  let out : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for t in pt.trajectory.turns {
    for tc in t.tool_calls {
      if tc.call_id != "" && !seen.contains(tc.call_id) {
        out.push(tc.call_id)
        seen.set(tc.call_id, true)
      }
    }
  }
  out
}

///|
fn ddmin_call_subset_single(
  base : ProvenanceTrajectory,
  orig_known_calls : Map[String, Bool],
  all_turns : Map[Int32, Bool],
  target : SemanticTarget,
  stats : MinStats,
  seed : Int32,
  initial_calls : Array[String],
) -> (Array[String], Bool) {
  let mut current = initial_calls
  let mut n = 2
  let mut reduced = false
  if current.length() <= 1 {
    return (current, false)
  }
  let build_for = fn(subset : Array[String]) -> ProvenanceTrajectory {
    let kcalls : Map[String, Bool] = Map([])
    for id in subset {
      kcalls.set(id, true)
    }
    rebuild_sliced_trajectory(
      base,
      all_turns,
      kcalls,
      target.claim_id != "",
      target.turn_index,
      target.claim_id,
    )
  }

  while current.length() >= 2 && n <= current.length() {
    let len = current.length()
    let chunk = (len + n - 1) / n
    let mut progress = false
    let rot = if seed >= 0 { seed % n } else { -seed % n }
    for step = 0; step < n; step = step + 1 {
      let idx = (step + rot) % n
      let start = idx * chunk
      let end_pos = if start + chunk < len { start + chunk } else { len }
      if start >= len {
        continue
      }
      let comp : Array[String] = []
      for i = 0; i < len; i = i + 1 {
        if i < start || i >= end_pos {
          comp.push(current[i])
        }
      }
      if comp.length() >= len {
        continue
      }
      let (t_ok, b_ok, s_ok, e_ok) = evaluate_batch_candidate(
        [build_for(comp)],
        orig_known_calls,
        target,
        stats,
      )
      if t_ok && b_ok && s_ok && e_ok {
        current = comp
        n = if n > 2 { n - 1 } else { 2 }
        progress = true
        reduced = true
        break
      }
    }
    if progress {
      continue
    }
    if n > 2 {
      for step = 0; step < n; step = step + 1 {
        let idx = (step + rot) % n
        let start = idx * chunk
        let end_pos = if start + chunk < len { start + chunk } else { len }
        if start >= len {
          continue
        }
        let sub : Array[String] = []
        for i = start; i < end_pos; i = i + 1 {
          sub.push(current[i])
        }
        if sub.is_empty() || sub.length() >= len {
          continue
        }
        let (t_ok, b_ok, s_ok, e_ok) = evaluate_batch_candidate(
          [build_for(sub)],
          orig_known_calls,
          target,
          stats,
        )
        if t_ok && b_ok && s_ok && e_ok {
          current = sub
          n = 2
          progress = true
          reduced = true
          break
        }
      }
    }
    if !progress {
      if n >= len {
        break
      }
      n = if n * 2 < len { n * 2 } else { len }
    }
  }
  (current, reduced)
}

///|
fn make_absent_report(
  target_rule : String,
  seed : Int32,
  items : Array[ProvenanceTrajectory],
  orig_bytes : Int32,
) -> MinimizeReport {
  let o_rows = items.length()
  let o_turns = count_batch_turns(items)
  let o_calls = count_batch_calls(items)
  let tref = if !items.is_empty() {
    "traj#" + content_fingerprint(items[0].trajectory.id)
  } else {
    "traj#0"
  }
  {
    status: "target_absent",
    target_rule,
    target_coordinate: "",
    seed,
    original_rows: o_rows,
    original_turns: o_turns,
    original_calls: o_calls,
    original_bytes: orig_bytes,
    minimized_rows: o_rows,
    minimized_turns: o_turns,
    minimized_calls: o_calls,
    minimized_bytes: orig_bytes,
    call_reduction_bps: 0,
    turn_reduction_bps: 0,
    byte_reduction_bps: 0,
    reaudit_count: 1,
    cache_hits: 0,
    target_preserved: false,
    logical_binding_preserved: false,
    strict_schema_valid: true,
    no_new_synthetic_errors: true,
    optimality_class: "target_absent",
    is_global_minimum_proven: false,
    stages_applied: ["whole_batch_audit"],
    trajectory_ref: tref,
  }
}

///|
fn serialize_batch_jsonl(items : Array[ProvenanceTrajectory]) -> String {
  let buf = StringBuilder()
  for i = 0; i < items.length(); i = i + 1 {
    buf.write_string(serialize_provenance_trajectory(items[i]))
    buf.write_char('\n')
  }
  buf.to_string()
}

///|
fn minimize_internal(
  input : String,
  target_rule : String,
  seed : Int32,
  sel_row : Int32,
  sel_turn : Int32,
  sel_cit : Int32,
  sel_call : Int32,
) -> Result[
  (MinimizeReport, Array[ProvenanceTrajectory], SemanticTarget?),
  String,
] {
  let items : Array[ProvenanceTrajectory] = []
  let clean_cache : Map[String, Bool] = Map([])
  for line in strip_bom(input).split("\n") {
    let raw = line.trim().to_owned()
    if raw == "" {
      continue
    }
    match parse_publishable_trajectory_json(raw, clean_id_cache=clean_cache) {
      Ok(pt) => items.push(pt)
      Err(e) => return Err(e)
    }
  }
  if items.is_empty() {
    return Err("empty input")
  }
  let orig_rows = items.length()
  let orig_turns = count_batch_turns(items)
  let orig_calls = count_batch_calls(items)
  let orig_bytes = utf8_byte_len(strip_bom(input).trim().to_owned())

  // Single whole-batch strict audit (NEVER isolate rows before establishing target!)
  let (batch_audit, per_row, dup_call_global) = audit_provenance_batch_detailed(
    items,
    config=ProvenanceConfig::strict(),
  )
  let target = match
    find_semantic_target_in_batch(
      items, batch_audit, per_row, dup_call_global, target_rule, sel_row, sel_turn,
      sel_cit, sel_call,
    ) {
    Some(t) => t
    None =>
      return Ok(
        (make_absent_report(target_rule, seed, items, orig_bytes), items, None),
      )
  }

  let target_coord = format_target_coord(target)
  let stats : MinStats = { reaudits: 1, cache_hits: 0, cache: Map([]), }
  let stages : Array[String] = ["whole_batch_audit"]

  let orig_known_calls : Map[String, Bool] = Map([])
  for pt in items {
    for id in collect_all_call_ids(pt) {
      orig_known_calls.set(id, true)
    }
  }

  // Case 1: Multi-row cross-batch conflict (keep ALL witness rows, never collapse to 1 row!)
  if target.is_cross_row_dup || target.witness_rows.length() > 1 {
    let witness_batch : Array[ProvenanceTrajectory] = []
    for wi in target.witness_rows {
      witness_batch.push(items[wi])
    }
    let (t_ok, b_ok, s_ok, e_ok) = evaluate_batch_candidate(
      witness_batch, orig_known_calls, target, stats,
    )
    if witness_batch.length() < orig_rows {
      stages.push("witness_row_isolation")
    }
    let final_batch = if t_ok && b_ok && s_ok && e_ok {
      witness_batch
    } else {
      items
    }
    let min_rows = final_batch.length()
    let min_turns = count_batch_turns(final_batch)
    let min_calls = count_batch_calls(final_batch)
    let min_bytes = utf8_byte_len(
      serialize_batch_jsonl(final_batch).trim().to_owned(),
    )
    let opt = if final_batch.length() < orig_rows {
      "witness_rows_only"
    } else {
      "unsupported_cross_row_conflict"
    }
    let status = if final_batch.length() < orig_rows {
      "minimized"
    } else {
      "unsupported"
    }
    return Ok(
      (
        {
          status,
          target_rule,
          target_coordinate: target_coord,
          seed,
          original_rows: orig_rows,
          original_turns: orig_turns,
          original_calls: orig_calls,
          original_bytes: orig_bytes,
          minimized_rows: min_rows,
          minimized_turns: min_turns,
          minimized_calls: min_calls,
          minimized_bytes: min_bytes,
          call_reduction_bps: reduction_bps(orig_calls, min_calls),
          turn_reduction_bps: reduction_bps(orig_turns, min_turns),
          byte_reduction_bps: reduction_bps(orig_bytes, min_bytes),
          reaudit_count: stats.reaudits,
          cache_hits: stats.cache_hits,
          target_preserved: t_ok,
          logical_binding_preserved: b_ok,
          strict_schema_valid: s_ok,
          no_new_synthetic_errors: e_ok,
          optimality_class: opt,
          is_global_minimum_proven: false,
          stages_applied: stages,
          trajectory_ref: "traj#" + content_fingerprint(target.witness_row_id),
        },
        final_batch,
        Some(target),
      ),
    )
  }

  // Case 2: Single-row target verified under whole-batch semantics
  let base_pt = items[target.primary_row_idx]
  if orig_rows > 1 {
    let (iso_t, iso_b, iso_s, iso_e) = evaluate_batch_candidate(
      [base_pt],
      orig_known_calls,
      target,
      stats,
    )
    if !(iso_t && iso_b && iso_s && iso_e) {
      // Cannot isolate safely without breaking whole-batch target semantics!
      return Ok(
        (
          {
            status: "unsupported",
            target_rule,
            target_coordinate: target_coord,
            seed,
            original_rows: orig_rows,
            original_turns: orig_turns,
            original_calls: orig_calls,
            original_bytes: orig_bytes,
            minimized_rows: orig_rows,
            minimized_turns: orig_turns,
            minimized_calls: orig_calls,
            minimized_bytes: orig_bytes,
            call_reduction_bps: 0,
            turn_reduction_bps: 0,
            byte_reduction_bps: 0,
            reaudit_count: stats.reaudits,
            cache_hits: stats.cache_hits,
            target_preserved: true,
            logical_binding_preserved: true,
            strict_schema_valid: true,
            no_new_synthetic_errors: true,
            optimality_class: "unsupported_batch_dependent",
            is_global_minimum_proven: false,
            stages_applied: stages,
            trajectory_ref: "traj#" + content_fingerprint(base_pt.trajectory.id),
          },
          items,
          Some(target),
        ),
      )
    }
    stages.push("row_isolation")
  }

  let mut best_pt = base_pt
  let mut used_slice = false
  let mut used_ddmin = false

  // Backward dependency slice preserving retry_of ancestors & earliest user anchor
  let slice_binding : LogicalTargetBinding = {
    row_idx: target.primary_row_idx,
    rule_id: target.rule_id,
    turn_index: target.turn_index,
    claim_id: target.claim_id,
    call_id: target.call_id,
    baseline_error_counts: target.baseline_batch_counts,
  }
  let sliced = compute_backward_slice(base_pt, slice_binding)
  if count_calls(sliced) < count_calls(best_pt) ||
    sliced.trajectory.turns.length() < best_pt.trajectory.turns.length() {
    let (t_ok, b_ok, s_ok, e_ok) = evaluate_batch_candidate(
      [sliced],
      orig_known_calls,
      target,
      stats,
    )
    if t_ok && b_ok && s_ok && e_ok {
      best_pt = sliced
      used_slice = true
      stages.push("backward_dependency_slice")
    }
  }

  // Deterministic ddmin over remaining calls
  let kept_turns = collect_all_turns(best_pt)
  let call_ids = collect_all_call_ids(best_pt)
  let (min_calls, call_reduced) = ddmin_call_subset_single(
    best_pt, orig_known_calls, kept_turns, target, stats, seed, call_ids,
  )
  if call_reduced {
    let kcalls : Map[String, Bool] = Map([])
    for id in min_calls {
      kcalls.set(id, true)
    }
    best_pt = rebuild_sliced_trajectory(
      best_pt,
      kept_turns,
      kcalls,
      target.claim_id != "",
      target.turn_index,
      target.claim_id,
    )
    used_ddmin = true
    stages.push("ddmin_calls")
  }

  // Drop removable non-essential turns (preserving target turn, owning turns, earliest user anchor)
  let final_turns_map = collect_all_turns(best_pt)
  let kcalls_final : Map[String, Bool] = Map([])
  for id in collect_all_call_ids(best_pt) {
    kcalls_final.set(id, true)
  }
  let turn_indices : Array[Int32] = []
  for t in best_pt.trajectory.turns {
    turn_indices.push(t.turn_index)
  }
  let mut anchor_user_turn = -1
  for t in best_pt.trajectory.turns {
    if t.role == "user" {
      anchor_user_turn = t.turn_index
      break
    }
  }
  let mut turn_reduced = false
  for ti in turn_indices {
    if ti == target.turn_index ||
      ti == anchor_user_turn ||
      final_turns_map.length() <= 1 {
      continue
    }
    let mut owns_call = false
    for t in best_pt.trajectory.turns {
      if t.turn_index == ti && !t.tool_calls.is_empty() {
        owns_call = true
        break
      }
    }
    if owns_call {
      continue
    }
    final_turns_map.remove(ti)
    let cand = rebuild_sliced_trajectory(
      best_pt,
      final_turns_map,
      kcalls_final,
      target.claim_id != "",
      target.turn_index,
      target.claim_id,
    )
    let (t_ok, b_ok, s_ok, e_ok) = evaluate_batch_candidate(
      [cand],
      orig_known_calls,
      target,
      stats,
    )
    if t_ok && b_ok && s_ok && e_ok {
      best_pt = cand
      turn_reduced = true
    } else {
      final_turns_map.set(ti, true)
    }
  }
  if turn_reduced {
    used_ddmin = true
    stages.push("ddmin_turns")
  }

  let (t_ok, b_ok, s_ok, e_ok) = evaluate_batch_candidate(
    [best_pt],
    orig_known_calls,
    target,
    stats,
  )
  let min_turns = best_pt.trajectory.turns.length()
  let min_calls_cnt = count_calls(best_pt)
  let min_bytes = utf8_byte_len(serialize_provenance_trajectory(best_pt))
  let opt_class = if used_slice && used_ddmin {
    "dependency_slice_plus_ddmin_1_minimal"
  } else if used_slice {
    "dependency_slice_only"
  } else if used_ddmin {
    "ddmin_1_minimal"
  } else {
    "unminimized_baseline"
  }
  let status = if used_slice || used_ddmin || orig_rows > 1 {
    "minimized"
  } else {
    "unminimized_baseline"
  }

  Ok(
    (
      {
        status,
        target_rule,
        target_coordinate: target_coord,
        seed,
        original_rows: orig_rows,
        original_turns: orig_turns,
        original_calls: orig_calls,
        original_bytes: orig_bytes,
        minimized_rows: 1,
        minimized_turns: min_turns,
        minimized_calls: min_calls_cnt,
        minimized_bytes: min_bytes,
        call_reduction_bps: reduction_bps(orig_calls, min_calls_cnt),
        turn_reduction_bps: reduction_bps(orig_turns, min_turns),
        byte_reduction_bps: reduction_bps(orig_bytes, min_bytes),
        reaudit_count: stats.reaudits,
        cache_hits: stats.cache_hits,
        target_preserved: t_ok,
        logical_binding_preserved: b_ok,
        strict_schema_valid: s_ok,
        no_new_synthetic_errors: e_ok,
        optimality_class: opt_class,
        is_global_minimum_proven: false,
        stages_applied: stages,
        trajectory_ref: "traj#" + content_fingerprint(best_pt.trajectory.id),
      },
      [best_pt],
      Some(target),
    ),
  )
}

///|
/// Diagnostic-only minimal fault reproduction (whole-batch semantics, zero raw echo).
pub fn minimize_fault_jsonl(
  input : String,
  target_rule : String,
  seed : Int32,
) -> Result[MinimizeReport, String] {
  minimize_fault_selected_jsonl(input, target_rule, seed, 0, 0, 0, 0)
}

///|
/// Variant accepting explicit 1-based anonymous target coordinates (`0` = wildcard).
pub fn minimize_fault_selected_jsonl(
  input : String,
  target_rule : String,
  seed : Int32,
  target_row : Int32,
  target_turn : Int32,
  target_citation : Int32,
  target_call : Int32,
) -> Result[MinimizeReport, String] {
  match
    minimize_internal(
      input, target_rule, seed, target_row, target_turn, target_citation, target_call,
    ) {
    Ok((report, _, _)) => Ok(report)
    Err(e) => Err(e)
  }
}

///|
/// Produce a redacted & independently re-audited minimal reproducer envelope.
/// NEVER exports when `status == "target_absent"`, `!target_preserved`,
/// privacy rules (`R06-*`/`R07-*`), or privacy residual exists after redaction.
/// Verifies the EXACT SAME logical target binding (not just matching rule_id).
pub fn minimize_fault_repro_jsonl(
  input : String,
  target_rule : String,
  seed : Int32,
) -> Result[MinimizeReproEnvelope, String] {
  minimize_fault_repro_selected_jsonl(input, target_rule, seed, 0, 0, 0, 0)
}

///|
/// Variant accepting explicit 1-based anonymous target coordinates (`0` = wildcard).
pub fn minimize_fault_repro_selected_jsonl(
  input : String,
  target_rule : String,
  seed : Int32,
  target_row : Int32,
  target_turn : Int32,
  target_citation : Int32,
  target_call : Int32,
) -> Result[MinimizeReproEnvelope, String] {
  let (report, best_batch, target_opt) = match
    minimize_internal(
      input, target_rule, seed, target_row, target_turn, target_citation, target_call,
    ) {
    Ok(triple) => triple
    Err(e) => return Err(e)
  }
  let target = match target_opt {
    Some(t) => t
    None =>
      return Ok({
        report,
        safe_to_write: false,
        reason: "target_absent",
        redacted_jsonl: "",
      })
  }
  if report.status == "target_absent" || !report.target_preserved {
    return Ok({
      report,
      safe_to_write: false,
      reason: "target_absent",
      redacted_jsonl: "",
    })
  }
  if report.status == "unsupported" {
    return Ok({
      report,
      safe_to_write: false,
      reason: "unsupported_cross_row_conflict",
      redacted_jsonl: "",
    })
  }
  if target_rule.has_prefix("R06-") || target_rule.has_prefix("R07-") {
    return Ok({
      report,
      safe_to_write: false,
      reason: "privacy_rule_reproducer_not_exported",
      redacted_jsonl: "",
    })
  }
  let redacted_batch : Array[ProvenanceTrajectory] = []
  for pt in best_batch {
    redacted_batch.push(redact_provenance_trajectory(pt))
  }
  let wire = serialize_batch_jsonl(redacted_batch)
  let reparsed : Array[ProvenanceTrajectory] = []
  let cache : Map[String, Bool] = Map([])
  for line in strip_bom(wire).split("\n") {
    let raw = line.trim().to_owned()
    if raw == "" {
      continue
    }
    match parse_publishable_trajectory_json(raw, clean_id_cache=cache) {
      Ok(p) => reparsed.push(p)
      Err(_) =>
        return Ok({
          report,
          safe_to_write: false,
          reason: "redacted_repro_failed_strict_schema",
          redacted_jsonl: "",
        })
    }
  }
  let (recheck, recheck_rows, _) = audit_provenance_batch_detailed(
    reparsed,
    config=ProvenanceConfig::strict(),
  )
  let mut has_privacy = false
  for f in recheck.findings {
    if f.rule_id.has_prefix("R06-") || f.rule_id.has_prefix("R07-") {
      has_privacy = true
    }
  }
  if has_privacy {
    return Ok({
      report,
      safe_to_write: false,
      reason: "redacted_repro_has_privacy_residual",
      redacted_jsonl: "",
    })
  }
  // Re-verify the EXACT SAME logical target binding (not just matching rule_id!)
  let has_exact_target = check_logical_binding_batch(
    reparsed, recheck_rows, recheck, target,
  )
  if !has_exact_target {
    return Ok({
      report,
      safe_to_write: false,
      reason: "redacted_repro_lost_target_violation",
      redacted_jsonl: "",
    })
  }
  Ok({
    report,
    safe_to_write: true,
    reason: "redacted_and_reaudited_ok",
    redacted_jsonl: wire,
  })
}
