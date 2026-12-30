///|
/// Pure MoonBit minimal fault reproduction engine combining:
/// 1. Failing row isolation
/// 2. Backward dependency slicing (`compute_backward_slice`)
/// 3. Deterministic Delta Debugging (`ddmin`) with memoized evaluation cache
/// 4. Strict preservation oracle (strict schema + exact logical binding +
///    ZERO new synthetic error inflation)
///
/// Explicitly distinguishes `dependency_slice_plus_ddmin_local_minimum`,
/// `dependency_slice_only`, and `ddmin_local_minimum` — NEVER falsely claims
/// global minimality (`is_global_minimum_proven` is always `false`).

///|
#derive(Eq, Debug, ToJson)
pub struct MinimizeReport {
  target_rule : String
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
priv struct MinStats {
  mut reaudits : Int32
  mut cache_hits : Int32
  cache : Map[UInt64, Bool]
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
fn fnv1a_mask_hash(
  seed : Int32,
  turns : Array[Turn],
  cits_count : Int32,
) -> UInt64 {
  let mut h : UInt64 = 14695981039346656037UL
  let mix = fn(v : Int32) {
    h = h ^ v.to_uint64()
    h = h * 1099511628211UL
  }
  mix(seed)
  mix(turns.length())
  mix(cits_count)
  for t in turns {
    mix(t.turn_index)
    mix(t.tool_calls.length())
    for tc in t.tool_calls {
      for ch in tc.call_id {
        mix(ch.to_int())
      }
      mix(255)
    }
  }
  h
}

///|
fn find_target_binding(
  items : Array[ProvenanceTrajectory],
  target_rule : String,
) -> Result[LogicalTargetBinding, String] {
  let mut best_row = -1
  let mut chosen_turn_idx = -1
  let mut chosen_claim_id = ""
  let mut chosen_call_id = ""
  let mut chosen_baseline : Map[String, Int32] = Map([])

  for i = 0; i < items.length(); i = i + 1 {
    let pt = items[i]
    let rep = audit_provenance_trajectories(
      [pt],
      config=ProvenanceConfig::strict(),
    )
    let rc = count_rule_map(rep)
    if !rc.contains(target_rule) {
      continue
    }
    best_row = i
    chosen_baseline = rc
    // Prefer exact citation-level binding when available
    for cr in rep.citation_results {
      let matched = match cr.status {
        Failed(rid) => rid == target_rule
        Unverifiable(_) => target_rule == "R08-UNVERIFIABLE-EVIDENCE"
        Verified => false
      }
      if matched &&
        cr.turn_pos >= 1 &&
        cr.turn_pos <= pt.trajectory.turns.length() {
        let turn = pt.trajectory.turns[cr.turn_pos - 1]
        chosen_turn_idx = turn.turn_index
        for tm in pt.provenance.turn_meta {
          if tm.turn_index == turn.turn_index &&
            cr.citation_pos >= 1 &&
            cr.citation_pos <= tm.citations.length() {
            let cit = tm.citations[cr.citation_pos - 1]
            chosen_claim_id = cit.claim_id
            if cr.call_pos >= 1 && cr.call_pos <= cit.call_ids.length() {
              chosen_call_id = cit.call_ids[cr.call_pos - 1]
            } else if !cit.call_ids.is_empty() {
              chosen_call_id = cit.call_ids[0]
            }
            break
          }
        }
        break
      }
    }
    // Fallback for non-citation rules (e.g. R08-RETRY-CYCLE, R05, R06)
    if chosen_turn_idx == -1 && !pt.trajectory.turns.is_empty() {
      for t in pt.trajectory.turns {
        if t.role == "assistant" {
          chosen_turn_idx = t.turn_index
          break
        }
      }
      if chosen_turn_idx == -1 {
        chosen_turn_idx = pt.trajectory.turns[0].turn_index
      }
    }
    break
  }
  if best_row == -1 {
    return Err("target rule not found in input")
  }
  Ok({
    row_idx: best_row,
    rule_id: target_rule,
    turn_index: chosen_turn_idx,
    claim_id: chosen_claim_id,
    call_id: chosen_call_id,
    baseline_error_counts: chosen_baseline,
  })
}

///|
fn check_logical_binding_in_report(
  pt : ProvenanceTrajectory,
  rep : ProvenanceAuditReport,
  target : LogicalTargetBinding,
) -> Bool {
  if target.claim_id == "" && target.call_id == "" {
    return count_rule_map(rep).contains(target.rule_id)
  }
  for cr in rep.citation_results {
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
  false
}

///|
fn evaluate_candidate(
  candidate : ProvenanceTrajectory,
  orig_known_calls : Map[String, Bool],
  target : LogicalTargetBinding,
  stats : MinStats,
  seed : Int32,
) -> (Bool, Bool, Bool, Bool) {
  let cit_count = candidate.provenance.turn_meta.fold(init=0, fn(acc, tm) {
    acc + tm.citations.length()
  })
  let h = fnv1a_mask_hash(seed, candidate.trajectory.turns, cit_count)
  match stats.cache.get(h) {
    Some(ok) => {
      stats.cache_hits = stats.cache_hits + 1
      return (ok, ok, ok, ok)
    }
    None => ()
  }
  stats.reaudits = stats.reaudits + 1
  if has_dangling_retry_ref(orig_known_calls, candidate) {
    stats.cache.set(h, false)
    return (false, false, true, false)
  }
  let wire = serialize_provenance_trajectory(candidate)
  let parsed = match parse_publishable_trajectory_json(wire) {
    Ok(p) => p
    Err(_) => {
      stats.cache.set(h, false)
      return (false, false, false, false)
    }
  }
  let rep = audit_provenance_trajectories(
    [parsed],
    config=ProvenanceConfig::strict(),
  )
  let rc = count_rule_map(rep)
  let target_ok = rc.contains(target.rule_id)
  let binding_ok = if target_ok {
    check_logical_binding_in_report(parsed, rep, target)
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
    let base_cnt = match target.baseline_error_counts.get(rid) {
      Some(b) => b
      None => 0
    }
    if cnt > base_cnt {
      no_new_err = false
      break
    }
  }
  let ok = target_ok && binding_ok && no_new_err
  stats.cache.set(h, ok)
  (target_ok, binding_ok, true, no_new_err)
}

///|
fn ddmin_call_subset(
  base : ProvenanceTrajectory,
  orig_known_calls : Map[String, Bool],
  all_turns : Map[Int32, Bool],
  target : LogicalTargetBinding,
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
    // Try complements first (classic Zeller ddmin removes one chunk at a time)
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
      let cand = build_for(comp)
      let (t_ok, b_ok, s_ok, e_ok) = evaluate_candidate(
        cand, orig_known_calls, target, stats, seed,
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
    // Try subsets directly when n > 2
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
        let cand = build_for(sub)
        let (t_ok, b_ok, s_ok, e_ok) = evaluate_candidate(
          cand, orig_known_calls, target, stats, seed,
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
fn minimize_internal(
  input : String,
  target_rule : String,
  seed : Int32,
) -> Result[(MinimizeReport, ProvenanceTrajectory), String] {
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
  let mut orig_turns = 0
  let mut orig_calls = 0
  for pt in items {
    orig_turns = orig_turns + pt.trajectory.turns.length()
    orig_calls = orig_calls + count_calls(pt)
  }
  let orig_bytes = utf8_byte_len(strip_bom(input).trim().to_owned())

  let target = match find_target_binding(items, target_rule) {
    Ok(t) => t
    Err(e) => return Err(e)
  }
  let base_pt = items[target.row_idx]
  let stats : MinStats = { reaudits: 0, cache_hits: 0, cache: Map([]), }
  let stages : Array[String] = []
  if orig_rows > 1 {
    stages.push("row_isolation")
  }

  let orig_known_calls : Map[String, Bool] = Map([])
  for id in collect_all_call_ids(base_pt) {
    orig_known_calls.set(id, true)
  }
  let mut best_pt = base_pt
  let mut used_slice = false
  let mut used_ddmin = false

  // Stage 2: Backward Dependency Slicing
  let sliced = compute_backward_slice(base_pt, target)
  let sliced_calls = count_calls(sliced)
  if sliced_calls < count_calls(best_pt) ||
    sliced.trajectory.turns.length() < best_pt.trajectory.turns.length() {
    let (t_ok, b_ok, s_ok, e_ok) = evaluate_candidate(
      sliced, orig_known_calls, target, stats, seed,
    )
    if t_ok && b_ok && s_ok && e_ok {
      best_pt = sliced
      used_slice = true
      stages.push("backward_dependency_slice")
    }
  }

  // Stage 3: Deterministic ddmin over remaining tool calls (respects retry closure)
  let kept_turns = collect_all_turns(best_pt)
  let call_ids = collect_all_call_ids(best_pt)
  let (min_calls, call_reduced) = ddmin_call_subset(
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

  // Stage 4: Try dropping non-essential turns (preserving target turn and any turn owning retained calls)
  let final_turns_map : Map[Int32, Bool] = collect_all_turns(best_pt)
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
    // Never delete a turn that owns a retained call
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
    let (t_ok, b_ok, s_ok, e_ok) = evaluate_candidate(
      cand, orig_known_calls, target, stats, seed,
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

  // Final strict verification of returned reproducer
  let (t_ok, b_ok, s_ok, e_ok) = evaluate_candidate(
    best_pt, orig_known_calls, target, stats, seed,
  )
  let min_turns = best_pt.trajectory.turns.length()
  let min_calls = count_calls(best_pt)
  let min_wire = serialize_provenance_trajectory(best_pt)
  let min_bytes = utf8_byte_len(min_wire)
  let opt_class = if used_slice && used_ddmin {
    "dependency_slice_plus_ddmin_local_minimum"
  } else if used_slice {
    "dependency_slice_only"
  } else if used_ddmin {
    "ddmin_local_minimum"
  } else {
    "unminimized_baseline"
  }
  let traj_ref = "traj#" + content_fingerprint(best_pt.trajectory.id)

  Ok(
    (
      {
        target_rule,
        seed,
        original_rows: orig_rows,
        original_turns: orig_turns,
        original_calls: orig_calls,
        original_bytes: orig_bytes,
        minimized_rows: 1,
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
        optimality_class: opt_class,
        is_global_minimum_proven: false,
        stages_applied: stages,
        trajectory_ref: traj_ref,
      },
      best_pt,
    ),
  )
}

///|
/// Diagnostic-only minimal fault reproduction (zero raw content/ID echo).
pub fn minimize_fault_jsonl(
  input : String,
  target_rule : String,
  seed : Int32,
) -> Result[MinimizeReport, String] {
  match minimize_internal(input, target_rule, seed) {
    Ok((report, _)) => Ok(report)
    Err(e) => Err(e)
  }
}

///|
/// Produce a redacted & independently re-audited minimal reproducer envelope
/// for explicit `--write-repro` output. Refuses export if target is a privacy
/// rule (`R06-*`/`R07-*`), if redaction leaves any privacy/uncertainty findings,
/// or if the target rule no longer reproduces after redaction.
pub fn minimize_fault_repro_jsonl(
  input : String,
  target_rule : String,
  seed : Int32,
) -> Result[MinimizeReproEnvelope, String] {
  let (report, best_pt) = match minimize_internal(input, target_rule, seed) {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }
  if target_rule.has_prefix("R06-") || target_rule.has_prefix("R07-") {
    return Ok({
      report,
      safe_to_write: false,
      reason: "privacy_rule_reproducer_not_exported",
      redacted_jsonl: "",
    })
  }
  let redacted_pt = redact_provenance_trajectory(best_pt)
  let wire = serialize_provenance_trajectory(redacted_pt) + "\n"
  let recheck = match audit_publishable_jsonl(wire) {
    Ok(r) => r
    Err(_) =>
      return Ok({
        report,
        safe_to_write: false,
        reason: "redacted_repro_failed_strict_schema",
        redacted_jsonl: "",
      })
  }
  let mut has_privacy = false
  let mut has_target = false
  for f in recheck.findings {
    if f.rule_id.has_prefix("R06-") || f.rule_id.has_prefix("R07-") {
      has_privacy = true
    }
    if f.rule_id == target_rule {
      has_target = true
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
  if !has_target {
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
