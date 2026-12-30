///|
/// One fixed policy evaluated by rerunning strict audit. No rewritten trace is exported.
#derive(ToJson, Eq, Debug)
pub struct WaitPolicyResult {
  budget_ms : Int32
  shifted_answers : Int32
  wait_upper_ms : Int64
  timed_out_candidates : Int32
  timeout_cost_ms : Int64
  modeled_total_ms : Int64
  late_edges : Int32
  verified : Int32
  unverifiable : Int32
  failed : Int32
  p0 : Int32
  verdict : String
}

///|
/// One-based coordinates only. A positive delay is rounded UP to whole milliseconds.
#derive(ToJson, Eq, Debug)
pub struct WaitDecision {
  row : Int32
  turn : Int32
  reason : String
  wait_ms : Int32
  critical_turn : Int32
  critical_call : Int32
}

///|
#derive(ToJson, Eq, Debug)
pub struct WaitReplay {
  wait_semantics : String
  rows : Int32
  answers : Int32
  candidates : Int32
  excluded : Int32
  policies : Array[WaitPolicyResult]
  details : Array[WaitDecision]
  omitted : Int32
}

///|
priv struct ReplaySource {
  turn : Int32
  call : Int32
  at : AuditInstant
  stamp : String
  async_mode : Bool
}

///|
/// Limit the model to direct, successful supporting evidence. Failed calls,
/// retry paths and negative evidence still go through the real audit unchanged.
fn replay_source(
  tc : ToolCall,
  pos : Int32,
  index : Int32,
  meta : CallProvenanceMeta?,
  min_bytes : Int32,
) -> ReplaySource? {
  if !is_valid_success_body(tc, min_bytes) {
    return None
  }
  let start = match parse_audit_instant(tc.started_at) {
    Ok(t) => t
    _ => return None
  }
  let finish = match parse_audit_instant(tc.finished_at) {
    Ok(t) => t
    _ => return None
  }
  if start > finish {
    return None
  }
  let mut stamp = tc.finished_at
  let mut async_mode = false
  if meta is Some(m) {
    if m.retry_of != "" {
      return None
    }
    async_mode = m.execution_mode is Async
    if m.delivered_at != "" {
      if m.execution_mode is Sync {
        return None
      }
      stamp = m.delivered_at
    } else if async_mode {
      return None
    }
  }
  let at = match parse_audit_instant(stamp) {
    Ok(t) => t
    _ => return None
  }
  if at < finish {
    return None
  }
  Some({ turn: pos, call: index, at, stamp, async_mode, })
}

///|
fn plan_wait(
  row : Int32,
  k : Int32,
  turns : Array[Turn],
  citations : Array[AnswerCitation],
  sources : Map[String, ReplaySource],
) -> (WaitDecision, String) {
  let blocked : WaitDecision = {
    row,
    turn: k + 1,
    reason: "unsupported",
    wait_ms: 0,
    critical_turn: 0,
    critical_call: 0,
  }
  let now = match parse_audit_instant(turns[k].timestamp) {
    Ok(t) => t
    _ => return (blocked, "")
  }
  if citations.is_empty() {
    return (blocked, "")
  }
  let mut latest = now
  let mut stamp = ""
  let mut ct = 0
  let mut cc = 0
  for c in citations {
    if c.role is NegativeEvidence || c.call_ids.is_empty() {
      return (blocked, "")
    }
    for id in c.call_ids {
      let src = match sources.get(id) {
        Some(s) => s
        None => return (blocked, "")
      }
      if src.turn > k + 1 || (src.at > now && !src.async_mode) {
        return (blocked, "")
      }
      if src.at > latest {
        latest = src.at
        stamp = src.stamp
        ct = src.turn
        cc = src.call
      }
    }
  }
  if stamp == "" {
    return ({ ..blocked, reason: "on_time", }, "")
  }
  let point = { ..blocked, critical_turn: ct, critical_call: cc, }
  if k + 1 < turns.length() {
    match parse_audit_instant(turns[k + 1].timestamp) {
      Ok(next) if next > latest => ()
      _ => return ({ ..point, reason: "next_turn", }, "")
    }
  }
  let delta = latest.ceil_delta(now)
  if delta > 60000L {
    return ({ ..point, reason: "over_limit", }, "")
  }
  ({ ..point, reason: "wait", wait_ms: delta.to_int(), }, stamp)
}

///|
/// Return the exact predecessor strictly before `t_next` at millisecond granularity
/// (or strip sub-millisecond fractional digits if present).
fn instant_strictly_before(t_next : AuditInstant) -> AuditInstant {
  if t_next.tail != "" {
    { ms: t_next.ms, tail: "", }
  } else {
    { ms: t_next.ms - 1L, tail: "", }
  }
}

///|
/// Partial-delivery planner used by `replay_wait_partial_jsonl` and
/// `compare_policies*`. Unlike legacy all-or-nothing `plan_wait`, this returns
/// BOTH the latest late instant and earliest late instant, and allows clamping
/// strictly before `next_turn` so earlier citations can still be rescued.
fn plan_partial_wait(
  row : Int32,
  k : Int32,
  turns : Array[Turn],
  citations : Array[AnswerCitation],
  sources : Map[String, ReplaySource],
) -> (WaitDecision, String, String, Bool) {
  let blocked : WaitDecision = {
    row,
    turn: k + 1,
    reason: "unsupported",
    wait_ms: 0,
    critical_turn: 0,
    critical_call: 0,
  }
  let now = match parse_audit_instant(turns[k].timestamp) {
    Ok(t) => t
    _ => return (blocked, "", "", false)
  }
  if citations.is_empty() {
    return (blocked, "", "", false)
  }
  let mut latest = now
  let mut latest_stamp = ""
  let mut has_earliest = false
  let mut earliest = now
  let mut earliest_stamp = ""
  let mut ct = 0
  let mut cc = 0
  for c in citations {
    if c.role is NegativeEvidence || c.call_ids.is_empty() {
      return (blocked, "", "", false)
    }
    for id in c.call_ids {
      let src = match sources.get(id) {
        Some(s) => s
        None => return (blocked, "", "", false)
      }
      if src.turn > k + 1 || (src.at > now && !src.async_mode) {
        return (blocked, "", "", false)
      }
      if src.at > now {
        if src.at > latest {
          latest = src.at
          latest_stamp = src.stamp
          ct = src.turn
          cc = src.call
        }
        if !has_earliest || src.at < earliest {
          has_earliest = true
          earliest = src.at
          earliest_stamp = src.stamp
        }
      }
    }
  }
  if latest_stamp == "" {
    return ({ ..blocked, reason: "on_time", }, "", "", false)
  }
  let point = { ..blocked, critical_turn: ct, critical_call: cc, }
  let mut next_blocked = false
  if k + 1 < turns.length() {
    match parse_audit_instant(turns[k + 1].timestamp) {
      Ok(next) if next > latest => ()
      _ => next_blocked = true
    }
  }
  let delta = latest.ceil_delta(now)
  let capped_ms = if delta > 60000L { 60000 } else { delta.to_int() }
  let reason = if next_blocked {
    "next_turn"
  } else if delta > 60000L {
    "over_limit"
  } else {
    "wait"
  }
  (
    { ..point, reason, wait_ms: capped_ms, },
    latest_stamp,
    earliest_stamp,
    next_blocked,
  )
}

///|
/// LEGACY (`legacy_all_or_nothing`): Compare fixed wait caps for direct async citations.
/// Each answer either waits until ALL declared results arrive, or stays unchanged.
/// Kept intact for backward compatibility. Prefer `replay_wait_partial_jsonl` for
/// partial-delivery semantics aligned with `compare_policies_jsonl`.
pub fn replay_wait_jsonl(input : String) -> Result[WaitReplay, String] {
  if input.length() > 2097152 || utf8_byte_len(input) > 2097152 {
    return Err("limit")
  }
  let cfg = ProvenanceConfig::strict()
  let items : Array[ProvenanceTrajectory] = []
  let ids : Map[String, Bool] = Map([])
  let dup : Map[String, Bool] = Map([])
  let cache : Map[String, Bool] = Map([])
  for line in strip_bom(input).split("\n") {
    let raw = line.trim().to_owned()
    if raw == "" {
      continue
    }
    if items.length() >= 1000 || utf8_byte_len(raw) > 262144 {
      return Err("limit")
    }
    let pt = match
      parse_publishable_trajectory_json(raw, clean_id_cache=cache) {
      Ok(t) => t
      Err(_) => return Err("invalid")
    }
    items.push(pt)
    for turn in pt.trajectory.turns {
      for tc in turn.tool_calls {
        if ids.contains(tc.call_id) {
          dup.set(tc.call_id, true)
        }
        ids.set(tc.call_id, true)
      }
    }
  }
  if items.is_empty() {
    return Err("empty")
  }
  let plans : Array[Array[(WaitDecision, String)]] = []
  let details : Array[WaitDecision] = []
  let mut answers = 0
  let mut candidates = 0
  let mut excluded = 0
  for i, pt in items {
    let meta : Map[String, CallProvenanceMeta] = Map([])
    let cites : Map[Int32, Array[AnswerCitation]] = Map([])
    let sources : Map[String, ReplaySource] = Map([])
    let seen : Map[Int32, Bool] = Map([])
    let mut ambiguous = false
    let turns = pt.trajectory.turns
    for m in pt.provenance.call_meta {
      meta.set(m.call_id, m)
    }
    for m in pt.provenance.turn_meta {
      cites.set(m.turn_index, m.citations)
    }
    for k, t in turns {
      if seen.contains(t.turn_index) {
        ambiguous = true
      }
      seen.set(t.turn_index, true)
      for j, tc in t.tool_calls {
        if !dup.contains(tc.call_id) && tc.call_id != "" {
          if replay_source(
              tc,
              k + 1,
              j + 1,
              meta.get(tc.call_id),
              cfg.base.min_valid_content_bytes,
            )
            is Some(src) {
            sources.set(tc.call_id, src)
          }
        }
      }
    }
    let plan = []
    for k, t in turns {
      if t.role != "assistant" {
        continue
      }
      answers += 1
      let refs = if ambiguous {
        []
      } else {
        cites.get(t.turn_index).unwrap_or([])
      }
      let (decision, stamp) = plan_wait(i + 1, k, turns, refs, sources)
      if decision.reason == "on_time" {
        continue
      }
      if stamp == "" {
        excluded += 1
      } else {
        candidates += 1
        plan.push((decision, stamp))
      }
      if details.length() < 100 {
        details.push(decision)
      }
    }
    plans.push(plan)
  }
  let policies : Array[WaitPolicyResult] = []
  for cap in [0, 100, 500, 2000, 10000, 60000] {
    let batch : Array[ProvenanceTrajectory] = []
    let mut shifted = 0
    let mut cost = 0L
    for i, pt in items {
      let turns = pt.trajectory.turns.copy()
      for pair in plans[i] {
        let (d, stamp) = pair
        if d.wait_ms <= cap {
          let k = d.turn - 1
          turns[k] = { ..turns[k], timestamp: stamp, }
          shifted += 1
          cost += d.wait_ms.to_int64()
        }
      }
      batch.push({ ..pt, trajectory: { ..pt.trajectory, turns, }, })
    }
    let r = audit_provenance_trajectories(batch, config=cfg)
    let mut late = 0
    for edge in r.citation_results {
      if edge.status is Failed("R08-FUTURE-EVIDENCE") {
        late += 1
      }
    }
    // A timeout consumes its entire cap even when it solves no citation.
    // This cost model is separate from the all-or-nothing timestamp replay.
    let timeouts = if cap == 0 { 0 } else { candidates - shifted }
    let timeout_cost = timeouts.to_int64() * cap.to_int64()
    policies.push({
      budget_ms: cap,
      shifted_answers: shifted,
      wait_upper_ms: cost,
      timed_out_candidates: timeouts,
      timeout_cost_ms: timeout_cost,
      modeled_total_ms: cost + timeout_cost,
      late_edges: late,
      verified: r.summary.verified_citations,
      unverifiable: r.summary.unverifiable_citations,
      failed: r.summary.failed_citations,
      p0: r.p0_count,
      verdict: if r.verdict is Go {
        "GO"
      } else {
        "HOLD"
      },
    })
  }
  Ok({
    wait_semantics: "legacy_all_or_nothing",
    rows: items.length(),
    answers,
    candidates,
    excluded,
    policies,
    details,
    omitted: candidates + excluded - details.length(),
  })
}

///|
/// Partial-delivery replay using the exact same timestamp advancement and strict
/// re-audit core as `compare_policies_jsonl`. At each budget cap, every eligible
/// answer advances up to `min(latest_delivery, t_ans + cap)` (strictly before
/// `next_turn`), rescuing citations that arrive within the cap while leaving later
/// citations flagged.
pub fn replay_wait_partial_jsonl(input : String) -> Result[WaitReplay, String] {
  let items = match parse_policy_batch(input) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let cfg = ProvenanceConfig::strict()
  let (_, per_row, dup_global) = audit_provenance_batch_detailed(
    items,
    config=cfg,
  )
  let (answer_stats, _, _, answers) = build_answer_timings(
    items, per_row, dup_global, cfg,
  )
  let details : Array[WaitDecision] = []
  let mut candidates = 0
  let mut excluded = 0
  for st in answer_stats {
    if st.replayable_late_cits == 0 && st.unreplayable_late_cits == 0 {
      continue
    }
    if st.all_late_replayable && st.needed_wait_ms > 0L {
      candidates += 1
    } else {
      excluded += 1
    }
    if details.length() < 100 {
      let wait_int = if st.needed_wait_ms > 60000L {
        60000
      } else {
        st.needed_wait_ms.to_int()
      }
      details.push({
        row: st.row_idx + 1,
        turn: st.turn_pos,
        reason: if st.all_late_replayable && st.needed_wait_ms > 0L {
          st.plan_reason
        } else {
          "unsupported"
        },
        wait_ms: if st.all_late_replayable {
          wait_int
        } else {
          0
        },
        critical_turn: st.critical_turn,
        critical_call: st.critical_call,
      })
    }
  }
  let policies : Array[WaitPolicyResult] = []
  for cap in [0, 100, 500, 2000, 10000, 60000] {
    let (_, r, _, waits, timeout_cost, _, shifted, timeouts) = shift_batch_partial_delivery(
      items,
      answer_stats,
      cap.to_int64(),
      false,
      cfg,
    )
    let mut cost = 0L
    for w in waits {
      cost = cost + w
    }
    let mut late = 0
    for edge in r.citation_results {
      if edge.status is Failed("R08-FUTURE-EVIDENCE") {
        late = late + 1
      }
    }
    policies.push({
      budget_ms: cap,
      shifted_answers: shifted,
      wait_upper_ms: cost,
      timed_out_candidates: timeouts,
      timeout_cost_ms: timeout_cost,
      modeled_total_ms: cost + timeout_cost,
      late_edges: late,
      verified: r.summary.verified_citations,
      unverifiable: r.summary.unverifiable_citations,
      failed: r.summary.failed_citations,
      p0: r.p0_count,
      verdict: if r.verdict is Go {
        "GO"
      } else {
        "HOLD"
      },
    })
  }
  Ok({
    wait_semantics: "partial_delivery",
    rows: items.length(),
    answers,
    candidates,
    excluded,
    policies,
    details,
    omitted: candidates + excluded - details.length(),
  })
}

///|
/// One counterfactual policy row in the upgraded Policy Lab comparison.
/// Strictly distinguishes `observed`, `counterfactual_estimate`, and
/// `unverifiable_requires_rerun` — NEVER overrides an observed `HOLD` with a
/// simulated `GO` for the underlying raw data.
#derive(ToJson, Eq, Debug)
pub struct PolicyMetricRow {
  policy_id : String
  family : String
  budget_ms : Int64
  epistemic_class : String
  evaluation_scope : String
  budget_source : String
  budget_window_mode : String
  eval_row_count : Int32
  eval_answers : Int32
  eval_total_citations : Int32
  observed_verdict : String
  projected_verdict : String
  cannot_override_observed_hold : Bool
  evidence_coverage_bps : Int32
  late_evidence : Int32
  abstention_rate_bps : Int32
  abstained_answers : Int32
  ready_claims : Int32
  blocked_claims : Int32
  rescued_claims : Int32
  latency_p50_ms : Int64
  latency_p95_ms : Int64
  latency_p99_ms : Int64
  retry_cost : Int32
  timeout_cost_ms : Int64
  residual_violations : Int32
  unverifiable_count : Int32
  original_unverifiable_citations : Int32
  deferred_citations : Int32
  deferred_claims : Int32
  unreplayable_late_citations : Int32
  pareto_optimal : Bool
}

///|
/// Same-cohort policy evaluation bundle. Every policy row inside a cohort
/// shares the exact same `evaluation_scope`, denominator, and observed verdict.
#derive(ToJson, Eq, Debug)
pub struct PolicyEvaluationCohort {
  evaluation_scope : String
  row_count : Int32
  answers : Int32
  total_citations : Int32
  observed_verdict : String
  observed_p0 : Int32
  budget_source_summary : String
  policies : Array[PolicyMetricRow]
  pareto_frontier_ids : Array[String]
}

///|
/// Chronological holdout evaluation where ALL candidate policies are scored
/// against the exact same held-out evaluation rows using frozen budgets
/// estimated ONLY from the strictly earlier training window.
/// Note: strict temporal non-overlap does NOT prove statistical independence.
#derive(ToJson, Eq, Debug)
pub struct HoldoutEvaluation {
  evaluation_scope : String
  split_independent : Bool
  temporal_non_overlap : Bool
  statistical_independence_proven : Bool
  split_status : String
  split_validation_reason : String
  train_row_count : Int32
  eval_row_count : Int32
  train_answers : Int32
  eval_answers : Int32
  eval_total_citations : Int32
  eval_observed_verdict : String
  eval_observed_p0 : Int32
  frozen_p90_budget_ms : Int64
  frozen_p95_budget_ms : Int64
  policies : Array[PolicyMetricRow]
  pareto_frontier_ids : Array[String]
}

///|
#derive(ToJson, Eq, Debug)
pub struct PolicyComparisonReport {
  wait_semantics : String
  rows : Int32
  answers : Int32
  total_citations : Int32
  observed_verdict : String
  observed_p0 : Int32
  simulation_only : Bool
  policies : Array[PolicyMetricRow]
  pareto_frontier_ids : Array[String]
  observed_latency_p50_ms : Int64
  observed_latency_p95_ms : Int64
  observed_latency_p99_ms : Int64
  percentile_budget_window_mode : String
  full_batch_evaluation : PolicyEvaluationCohort
  holdout_evaluation : HoldoutEvaluation
}

///|
fn nearest_rank_percentile(sorted : Array[Int64], pct : Int32) -> Int64 {
  let n = sorted.length()
  if n == 0 {
    return 0L
  }
  let num = n.to_int64() * pct.to_int64()
  let rank = ((num + 99L) / 100L).to_int()
  let idx = if rank < 1 { 0 } else if rank > n { n - 1 } else { rank - 1 }
  sorted[idx]
}

///|
fn ratio_bps(num : Int32, den : Int32) -> Int32 {
  if den <= 0 {
    return 0
  }
  let clamped = if num < 0 { 0 } else if num > den { den } else { num }
  (clamped.to_int64() * 10000L / den.to_int64()).to_int()
}

///|
/// Disjoint per-answer citation accounting derived from ONE whole-batch strict
/// audit. Every citation edge belongs to EXACTLY ONE bucket so no violation can
/// silently vanish and no counter can ever exceed `total_citations`.
priv struct AnswerCiteTiming {
  row_idx : Int32
  turn_pos : Int32
  replayable_late_cits : Int32
  unreplayable_late_cits : Int32
  needed_wait_ms : Int64
  all_late_replayable : Bool
  ans_instant : AuditInstant?
  latest_instant : AuditInstant?
  earliest_late_instant : AuditInstant?
  next_turn_instant : AuditInstant?
  plan_reason : String
  critical_turn : Int32
  critical_call : Int32
}

///|
/// Compute exact complete time bounds covering every turn timestamp, every
/// tool call `started_at` / `finished_at`, and every delivery timestamp
/// (including retries). Returns `complete = false` if any required timestamp
/// is missing or unparseable, or if an async call lacks `delivered_at`.
fn row_complete_time_bounds(
  pt : ProvenanceTrajectory,
) -> (AuditInstant, AuditInstant, Bool) {
  let zero = AuditInstant::from_millis(0L)
  let turns = pt.trajectory.turns
  if turns.is_empty() {
    return (zero, zero, false)
  }
  let meta : Map[String, CallProvenanceMeta] = Map([])
  for m in pt.provenance.call_meta {
    meta.set(m.call_id, m)
  }
  let mut has_any = false
  let mut lo = zero
  let mut hi = zero
  let mut complete = true
  let record = fn(inst : AuditInstant) {
    if !has_any {
      has_any = true
      lo = inst
      hi = inst
    } else {
      if inst < lo {
        lo = inst
      }
      if inst > hi {
        hi = inst
      }
    }
  }
  for t in turns {
    if t.timestamp == "" {
      complete = false
    } else {
      match parse_audit_instant(t.timestamp) {
        Ok(inst) => record(inst)
        Err(_) => complete = false
      }
    }
    for tc in t.tool_calls {
      if tc.started_at == "" {
        complete = false
      } else {
        match parse_audit_instant(tc.started_at) {
          Ok(inst) => record(inst)
          Err(_) => complete = false
        }
      }
      if tc.finished_at == "" {
        complete = false
      } else {
        match parse_audit_instant(tc.finished_at) {
          Ok(inst) => record(inst)
          Err(_) => complete = false
        }
      }
      match meta.get(tc.call_id) {
        Some(m) =>
          if m.delivered_at != "" {
            match parse_audit_instant(m.delivered_at) {
              Ok(inst) => record(inst)
              Err(_) => complete = false
            }
          } else if m.execution_mode is Async {
            complete = false
          }
        None => ()
      }
    }
  }
  for m in pt.provenance.call_meta {
    if m.delivered_at != "" {
      match parse_audit_instant(m.delivered_at) {
        Ok(inst) => record(inst)
        Err(_) => complete = false
      }
    }
  }
  (lo, hi, has_any && complete)
}

///|
/// Shared chronological time-window validator used by BOTH
/// `compare_policies_jsonl` and `compare_policies_split_jsonl`.
/// Checks complete event bounds (turns, starts, finishes, deliveries, retries)
/// using exact `AuditInstant` ordering with zero string-equality checks.
fn validate_chronological_window(
  train_items : Array[ProvenanceTrajectory],
  eval_items : Array[ProvenanceTrajectory],
) -> (Bool, String, String) {
  if train_items.is_empty() || eval_items.is_empty() {
    return (false, "in_sample_single_row_not_independent", "empty_partition")
  }
  let mut has_tr = false
  let mut tr_min = AuditInstant::from_millis(0L)
  let mut tr_max = AuditInstant::from_millis(0L)
  let mut all_ok = true
  for pt in train_items {
    let (lo, hi, ok) = row_complete_time_bounds(pt)
    if !ok {
      all_ok = false
    } else if !has_tr {
      has_tr = true
      tr_min = lo
      tr_max = hi
    } else {
      if lo < tr_min {
        tr_min = lo
      }
      if hi > tr_max {
        tr_max = hi
      }
    }
  }
  let mut has_ev = false
  let mut ev_min = AuditInstant::from_millis(0L)
  let mut ev_max = AuditInstant::from_millis(0L)
  for pt in eval_items {
    let (lo, hi, ok) = row_complete_time_bounds(pt)
    if !ok {
      all_ok = false
    } else if !has_ev {
      has_ev = true
      ev_min = lo
      ev_max = hi
    } else {
      if lo < ev_min {
        ev_min = lo
      }
      if hi > ev_max {
        ev_max = hi
      }
    }
  }
  if !all_ok || !has_tr || !has_ev {
    return (
      false, "non_independent_incomplete_timestamps", "incomplete_timestamps",
    )
  }
  if tr_max < ev_min {
    (true, "chronological_holdout", "strict_chronological_non_overlap")
  } else if ev_max < tr_min {
    (false, "non_independent_reverse_window", "reverse_future_train_past_eval")
  } else {
    (
      false, "non_independent_overlap_or_tie", "overlap_or_tie_or_identical_window",
    )
  }
}

///|
fn dominates(a : PolicyMetricRow, b : PolicyMetricRow) -> Bool {
  let le = a.residual_violations <= b.residual_violations &&
    a.latency_p95_ms <= b.latency_p95_ms &&
    a.timeout_cost_ms <= b.timeout_cost_ms &&
    a.abstention_rate_bps <= b.abstention_rate_bps
  let lt = a.residual_violations < b.residual_violations ||
    a.latency_p95_ms < b.latency_p95_ms ||
    a.timeout_cost_ms < b.timeout_cost_ms ||
    a.abstention_rate_bps < b.abstention_rate_bps
  le && lt
}

///|
fn parse_policy_batch(
  input : String,
) -> Result[Array[ProvenanceTrajectory], String] {
  if input.length() > 2097152 || utf8_byte_len(input) > 2097152 {
    return Err("limit")
  }
  let items : Array[ProvenanceTrajectory] = []
  let cache : Map[String, Bool] = Map([])
  for line in strip_bom(input).split("\n") {
    let raw = line.trim().to_owned()
    if raw == "" {
      continue
    }
    if items.length() >= 1000 || utf8_byte_len(raw) > 262144 {
      return Err("limit")
    }
    match parse_publishable_trajectory_json(raw, clean_id_cache=cache) {
      Ok(t) => items.push(t)
      Err(_) => return Err("invalid")
    }
  }
  if items.is_empty() {
    return Err("empty")
  }
  Ok(items)
}

///|
fn build_answer_timings(
  items : Array[ProvenanceTrajectory],
  per_row : Array[BatchRowProvenanceResult],
  dup_global : Map[String, Bool],
  cfg : ProvenanceConfig,
) -> (Array[AnswerCiteTiming], Array[Int64], Int64, Int32) {
  let answer_stats : Array[AnswerCiteTiming] = []
  let observed_waits : Array[Int64] = []
  let mut max_needed_ms = 0L
  let mut answers = 0

  for i, pt in items {
    let meta : Map[String, CallProvenanceMeta] = Map([])
    let cites : Map[Int32, Array[AnswerCitation]] = Map([])
    let sources : Map[String, ReplaySource] = Map([])
    let seen : Map[Int32, Bool] = Map([])
    let mut ambiguous = false
    let turns = pt.trajectory.turns
    for m in pt.provenance.call_meta {
      meta.set(m.call_id, m)
    }
    for m in pt.provenance.turn_meta {
      cites.set(m.turn_index, m.citations)
    }
    for k, t in turns {
      if seen.contains(t.turn_index) {
        ambiguous = true
      }
      seen.set(t.turn_index, true)
      for j, tc in t.tool_calls {
        if !dup_global.contains(tc.call_id) && tc.call_id != "" {
          if replay_source(
              tc,
              k + 1,
              j + 1,
              meta.get(tc.call_id),
              cfg.base.min_valid_content_bytes,
            )
            is Some(src) {
            sources.set(tc.call_id, src)
          }
        }
      }
    }
    let row_cits = per_row[i].citation_results
    for k, t in turns {
      if t.role != "assistant" {
        continue
      }
      let turn_pos = k + 1
      answers = answers + 1
      let refs = if ambiguous {
        []
      } else {
        cites.get(t.turn_index).unwrap_or([])
      }
      let (decision, stamp, earliest_stamp, _) = plan_partial_wait(
        i + 1,
        k,
        turns,
        refs,
        sources,
      )
      let mut rep_late_c = 0
      let mut unrep_late_c = 0
      for cr in row_cits {
        if cr.turn_pos != turn_pos {
          continue
        }
        match cr.status {
          Failed("R08-FUTURE-EVIDENCE") =>
            if stamp != "" && !ambiguous {
              rep_late_c = rep_late_c + 1
            } else {
              unrep_late_c = unrep_late_c + 1
            }
          _ => ()
        }
      }
      let wait_ms = if stamp != "" { decision.wait_ms.to_int64() } else { 0L }
      if wait_ms > 0L {
        observed_waits.push(wait_ms)
        if wait_ms > max_needed_ms {
          max_needed_ms = wait_ms
        }
      }
      let ans_inst : AuditInstant? = match parse_audit_instant(t.timestamp) {
        Ok(x) => Some(x)
        Err(_) => None
      }
      let latest_inst : AuditInstant? = if stamp != "" {
        match parse_audit_instant(stamp) {
          Ok(x) => Some(x)
          Err(_) => None
        }
      } else {
        None
      }
      let earliest_inst : AuditInstant? = if earliest_stamp != "" {
        match parse_audit_instant(earliest_stamp) {
          Ok(x) => Some(x)
          Err(_) => None
        }
      } else {
        None
      }
      let next_inst : AuditInstant? = if k + 1 < turns.length() {
        match parse_audit_instant(turns[k + 1].timestamp) {
          Ok(x) => Some(x)
          Err(_) => None
        }
      } else {
        None
      }
      answer_stats.push({
        row_idx: i,
        turn_pos,
        replayable_late_cits: rep_late_c,
        unreplayable_late_cits: unrep_late_c,
        needed_wait_ms: wait_ms,
        all_late_replayable: stamp != "" && unrep_late_c == 0 && !ambiguous,
        ans_instant: ans_inst,
        latest_instant: latest_inst,
        earliest_late_instant: earliest_inst,
        next_turn_instant: next_inst,
        plan_reason: decision.reason,
        critical_turn: decision.critical_turn,
        critical_call: decision.critical_call,
      })
    }
  }
  (answer_stats, observed_waits, max_needed_ms, answers)
}

///|
/// Convert an abstained assistant turn into a non-assistant `"tool"` turn so
/// base audit rules (R00–R07 privacy, URL, status, duplicate call IDs) continue
/// to inspect 100% of its tool calls while removing the asserted answer.
fn abstain_assistant_turn(
  pt : ProvenanceTrajectory,
  turn_pos : Int32,
  kept_claims : Array[AnswerCitation],
) -> ProvenanceTrajectory {
  let turns = pt.trajectory.turns.copy()
  let k = turn_pos - 1
  let target_idx = turns[k].turn_index
  let new_turn_meta : Array[TurnProvenanceMeta] = []
  for tm in pt.provenance.turn_meta {
    if tm.turn_index == target_idx {
      if !kept_claims.is_empty() {
        new_turn_meta.push({ turn_index: target_idx, citations: kept_claims, })
      }
    } else {
      new_turn_meta.push(tm)
    }
  }
  if kept_claims.is_empty() {
    turns[k] = { ..turns[k], role: "tool", }
  }
  {
    trajectory: { ..pt.trajectory, turns, },
    provenance: { ..pt.provenance, turn_meta: new_turn_meta, },
  }
}

///|
/// Shared partial-delivery advancement & strict re-audit core used by BOTH
/// `replay_wait_partial_jsonl` and `evaluate_policy_suite`.
/// - When `wait_first_only == false`: advances each eligible answer up to
///   `min(latest_instant, t_ans + cap)`, clamped strictly before `next_turn`.
/// - When `wait_first_only == true`: advances each eligible answer up to
///   `min(earliest_late_instant, t_ans + cap)`, clamped strictly before `next_turn`.
fn shift_batch_partial_delivery(
  items : Array[ProvenanceTrajectory],
  answer_stats : Array[AnswerCiteTiming],
  cap : Int64,
  wait_first_only : Bool,
  cfg : ProvenanceConfig,
) -> (
  Array[ProvenanceTrajectory],
  ProvenanceAuditReport,
  Array[BatchRowProvenanceResult],
  Array[Int64],
  Int64,
  Int32,
  Int32,
  Int32,
) {
  let turns_by_row : Array[Array[Turn]] = []
  for pt in items {
    turns_by_row.push(pt.trajectory.turns.copy())
  }
  let waits : Array[Int64] = []
  let mut timeout_cost = 0L
  let mut unrep_total = 0
  let mut shifted_count = 0
  let mut timeout_count = 0
  for st in answer_stats {
    unrep_total = unrep_total + st.unreplayable_late_cits
    let goal_opt = if wait_first_only {
      st.earliest_late_instant
    } else {
      st.latest_instant
    }
    if st.all_late_replayable && st.needed_wait_ms > 0L && cap > 0L {
      match (st.ans_instant, goal_opt) {
        (Some(t_ans), Some(t_goal)) => {
          let cap_inst = t_ans.add_millis(cap)
          let mut timed_out = t_goal > cap_inst
          let mut target = if timed_out { cap_inst } else { t_goal }
          let mut can_shift = target > t_ans
          match st.next_turn_instant {
            Some(t_next) =>
              if target >= t_next {
                let pred = instant_strictly_before(t_next)
                timed_out = true
                if pred > t_ans {
                  target = pred
                } else {
                  can_shift = false
                }
              }
            None => ()
          }
          if can_shift {
            let k = st.turn_pos - 1
            turns_by_row[st.row_idx][k] = {
              ..turns_by_row[st.row_idx][k],
              timestamp: target.to_iso8601_utc(),
            }
            let waited = target.ceil_delta(t_ans)
            waits.push(if waited > 0L { waited } else { 0L })
            shifted_count = shifted_count + 1
          } else {
            waits.push(0L)
          }
          if timed_out {
            timeout_cost = timeout_cost + cap
            timeout_count = timeout_count + 1
          }
        }
        _ => waits.push(0L)
      }
    } else {
      waits.push(0L)
    }
  }
  let batch : Array[ProvenanceTrajectory] = []
  for i, pt in items {
    batch.push({
      ..pt,
      trajectory: { ..pt.trajectory, turns: turns_by_row[i], },
    })
  }
  let (r, r_rows, _) = audit_provenance_batch_detailed(batch, config=cfg)
  (
    batch, r, r_rows, waits, timeout_cost, unrep_total, shifted_count, timeout_count,
  )
}

///|
/// Count claim-level readiness from a full strict batch audit. A claim is
/// `ready` iff ALL of its declared citation edges are `Verified`.
fn count_claim_readiness(
  items : Array[ProvenanceTrajectory],
  per_row : Array[BatchRowProvenanceResult],
) -> (Int32, Int32) {
  let mut ready = 0
  let mut blocked = 0
  for i, pt in items {
    let row_cits = per_row[i].citation_results
    let turns = pt.trajectory.turns
    for k, t in turns {
      if t.role != "assistant" {
        continue
      }
      let turn_pos = k + 1
      let mut has_meta = false
      for tm in pt.provenance.turn_meta {
        if tm.turn_index != t.turn_index {
          continue
        }
        has_meta = true
        for ci = 0; ci < tm.citations.length(); ci = ci + 1 {
          let cit_pos = ci + 1
          let mut saw_edge = false
          let mut all_verified = true
          for cr in row_cits {
            if cr.turn_pos == turn_pos && cr.citation_pos == cit_pos {
              saw_edge = true
              if !(cr.status is Verified) {
                all_verified = false
              }
            }
          }
          if saw_edge && all_verified {
            ready = ready + 1
          } else {
            blocked = blocked + 1
          }
        }
      }
      if !has_meta {
        ()
      }
    }
  }
  (ready, blocked)
}

///|
/// Core evaluator: scores ALL 8 strategy families on `items` using real
/// in-memory strict re-audits (zero manual P0 subtraction!).
/// Every policy row inside the returned list shares the EXACT SAME
/// `evaluation_scope`, denominator (`row_count`, `answers`, `total_citations`),
/// and `observed_verdict`.
fn evaluate_policy_suite(
  items : Array[ProvenanceTrajectory],
  evaluation_scope : String,
  pct_override : (Int64, Int64, String, String)?,
) -> (
  ProvenanceAuditReport,
  Array[PolicyMetricRow],
  Array[String],
  Int64,
  Int64,
  Int64,
  Int32,
  Int32,
) {
  let cfg = ProvenanceConfig::strict()
  let n_rows = items.length()
  let (base_audit, per_row, dup_global) = audit_provenance_batch_detailed(
    items,
    config=cfg,
  )
  let obs_verdict = if base_audit.verdict is Go { "GO" } else { "HOLD" }
  let total_cits = base_audit.summary.total_citations
  let orig_unv_total = base_audit.summary.unverifiable_citations
  let (base_ready_claims, base_blocked_claims) = count_claim_readiness(
    items, per_row,
  )
  let (answer_stats, observed_waits, max_needed_ms, answers) = build_answer_timings(
    items, per_row, dup_global, cfg,
  )
  let sorted_obs = observed_waits.copy()
  sorted_obs.sort()
  let obs_p50 = nearest_rank_percentile(sorted_obs, 50)
  let obs_p90 = nearest_rank_percentile(sorted_obs, 90)
  let obs_p95 = nearest_rank_percentile(sorted_obs, 95)
  let obs_p99 = nearest_rank_percentile(sorted_obs, 99)

  let (pct_p90, pct_p95, pct_mode, pct_source) = match pct_override {
    Some(v) => v
    None =>
      (
        obs_p90, obs_p95, "in_sample_single_row_not_independent", "in_sample_full_batch",
      )
  }

  let mut base_late_edges = 0
  let mut base_unrep_late = 0
  for st in answer_stats {
    base_late_edges = base_late_edges +
      st.replayable_late_cits +
      st.unreplayable_late_cits
    base_unrep_late = base_unrep_late + st.unreplayable_late_cits
  }
  let raw_policies : Array[PolicyMetricRow] = []

  // 1. immediate_answer (strictly observed)
  raw_policies.push({
    policy_id: "immediate_answer",
    family: "immediate_answer",
    budget_ms: 0L,
    epistemic_class: "observed",
    evaluation_scope,
    budget_source: "observed",
    budget_window_mode: "observed",
    eval_row_count: n_rows,
    eval_answers: answers,
    eval_total_citations: total_cits,
    observed_verdict: obs_verdict,
    projected_verdict: obs_verdict,
    cannot_override_observed_hold: true,
    evidence_coverage_bps: ratio_bps(
      base_audit.summary.verified_citations,
      total_cits,
    ),
    late_evidence: base_late_edges,
    abstention_rate_bps: 0,
    abstained_answers: 0,
    ready_claims: base_ready_claims,
    blocked_claims: base_blocked_claims,
    rescued_claims: 0,
    latency_p50_ms: 0L,
    latency_p95_ms: 0L,
    latency_p99_ms: 0L,
    retry_cost: 0,
    timeout_cost_ms: 0L,
    residual_violations: base_audit.p0_count,
    unverifiable_count: orig_unv_total,
    original_unverifiable_citations: orig_unv_total,
    deferred_citations: 0,
    deferred_claims: 0,
    unreplayable_late_citations: base_unrep_late,
    pareto_optimal: false,
  })

  let count_late_in_report = fn(r : ProvenanceAuditReport) -> Int32 {
    let mut late = 0
    for edge in r.citation_results {
      if edge.status is Failed("R08-FUTURE-EVIDENCE") {
        late = late + 1
      }
    }
    late
  }

  let eval_shifted_policy = fn(
    policy_id : String,
    family : String,
    cap : Int64,
    window_mode : String,
    budget_source : String,
    wait_first_only : Bool,
  ) -> PolicyMetricRow {
    let (shifted_batch, r, r_rows, waits, timeout_cost, unrep_total, _, _) = shift_batch_partial_delivery(
      items, answer_stats, cap, wait_first_only, cfg,
    )
    let (ready_c, blocked_c) = count_claim_readiness(shifted_batch, r_rows)
    let rescued_c = if ready_c > base_ready_claims {
      ready_c - base_ready_claims
    } else {
      0
    }
    waits.sort()
    {
      policy_id,
      family,
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      evaluation_scope,
      budget_source,
      budget_window_mode: window_mode,
      eval_row_count: n_rows,
      eval_answers: answers,
      eval_total_citations: total_cits,
      observed_verdict: obs_verdict,
      projected_verdict: if r.verdict is Go {
        "GO"
      } else {
        "HOLD"
      },
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(r.summary.verified_citations, total_cits),
      late_evidence: count_late_in_report(r),
      abstention_rate_bps: 0,
      abstained_answers: 0,
      ready_claims: ready_c,
      blocked_claims: blocked_c,
      rescued_claims: rescued_c,
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: 0,
      timeout_cost_ms: timeout_cost,
      residual_violations: r.p0_count,
      unverifiable_count: r.summary.unverifiable_citations,
      original_unverifiable_citations: orig_unv_total,
      deferred_citations: 0,
      deferred_claims: 0,
      unreplayable_late_citations: unrep_total,
      pareto_optimal: false,
    }
  }

  // 2. wait_first_delivery (waits until FIRST late async delivery, capped at 280ms)
  raw_policies.push(
    eval_shifted_policy(
      "wait_first_delivery_280ms", "wait_first_delivery", 280L, "fixed", "fixed_cap",
      true,
    ),
  )

  // 3. fixed_wait
  for cap in [100L, 500L, 2000L, 10000L, 60000L] {
    raw_policies.push(
      eval_shifted_policy(
        "fixed_wait_" + cap.to_string() + "ms",
        "fixed_wait",
        cap,
        "fixed",
        "fixed_cap",
        false,
      ),
    )
  }

  // 4. wait_all_required
  let wait_all_cap = if max_needed_ms > 60000L { 60000L } else { max_needed_ms }
  raw_policies.push(
    eval_shifted_policy(
      "wait_all_required", "wait_all_required", wait_all_cap, "fixed", "batch_max_required",
      false,
    ),
  )

  // 5. percentile_budget (ALWAYS evaluated against THIS cohort's `items`!)
  raw_policies.push(
    eval_shifted_policy(
      "percentile_budget_p90", "percentile_budget", pct_p90, pct_mode, pct_source,
      false,
    ),
  )
  raw_policies.push(
    eval_shifted_policy(
      "percentile_budget_p95", "percentile_budget", pct_p95, pct_mode, pct_source,
      false,
    ),
  )

  // 6. abstain_on_timeout (REAL in-memory re-audit; abstained answer turns become role="tool"
  //    so all tool calls remain audited for PII / R05 / R01 / R02!)
  for cap in [500L, 2000L, 10000L] {
    let (shifted, _, shifted_rows, waits, timeout_cost, unrep_total, _, _) = shift_batch_partial_delivery(
      items, answer_stats, cap, false, cfg,
    )
    let post_batch = shifted.copy()
    let mut abstained = 0
    let mut deferred_cits = 0
    let mut deferred_clms = 0
    for st in answer_stats {
      if !st.all_late_replayable || st.replayable_late_cits == 0 {
        continue
      }
      let rcits = shifted_rows[st.row_idx].citation_results
      let mut still_late = 0
      for cr in rcits {
        if cr.turn_pos == st.turn_pos &&
          cr.status is Failed("R08-FUTURE-EVIDENCE") {
          still_late = still_late + 1
        }
      }
      if still_late > 0 {
        let pt = post_batch[st.row_idx]
        let t_idx = pt.trajectory.turns[st.turn_pos - 1].turn_index
        for tm in pt.provenance.turn_meta {
          if tm.turn_index == t_idx {
            for c in tm.citations {
              deferred_clms = deferred_clms + 1
              deferred_cits = deferred_cits + c.call_ids.length()
            }
          }
        }
        post_batch[st.row_idx] = abstain_assistant_turn(pt, st.turn_pos, [])
        abstained = abstained + 1
      }
    }
    let (r_post, post_rows, _) = audit_provenance_batch_detailed(
      post_batch,
      config=cfg,
    )
    let (ready_c, rem_blocked_c) = count_claim_readiness(post_batch, post_rows)
    let rescued_c = if ready_c > base_ready_claims {
      ready_c - base_ready_claims
    } else {
      0
    }
    waits.sort()
    let unv_dedup = orig_unv_total + deferred_cits
    raw_policies.push({
      policy_id: "abstain_on_timeout_" + cap.to_string() + "ms",
      family: "abstain_on_timeout",
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      evaluation_scope,
      budget_source: "fixed_cap",
      budget_window_mode: "fixed",
      eval_row_count: n_rows,
      eval_answers: answers,
      eval_total_citations: total_cits,
      observed_verdict: obs_verdict,
      projected_verdict: if r_post.verdict is Go &&
        abstained == 0 &&
        unrep_total == 0 {
        "GO"
      } else {
        "HOLD"
      },
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(
        r_post.summary.verified_citations,
        total_cits,
      ),
      late_evidence: count_late_in_report(r_post),
      abstention_rate_bps: ratio_bps(abstained, answers),
      abstained_answers: abstained,
      ready_claims: ready_c,
      blocked_claims: rem_blocked_c + deferred_clms,
      rescued_claims: rescued_c,
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: 0,
      timeout_cost_ms: timeout_cost,
      residual_violations: r_post.p0_count,
      unverifiable_count: if unv_dedup <= total_cits {
        unv_dedup
      } else {
        total_cits
      },
      original_unverifiable_citations: orig_unv_total,
      deferred_citations: deferred_cits,
      deferred_claims: deferred_clms,
      unreplayable_late_citations: unrep_total,
      pareto_optimal: false,
    })
  }

  // 7. delay_claim_on_partial (ATOMIC claim-level filtering + REAL in-memory re-audit!
  //    A single claim with multiple call_ids is NEVER split. Clean inputs with zero
  //    deferred claims return GO rather than a hardcoded HOLD!)
  for cap in [500L, 2000L] {
    let (shifted, _, shifted_rows, waits, timeout_cost, unrep_total, _, _) = shift_batch_partial_delivery(
      items, answer_stats, cap, false, cfg,
    )
    let post_batch = shifted.copy()
    let mut abstained = 0
    let mut deferred_cits = 0
    let mut deferred_clms = 0
    for st in answer_stats {
      if !st.all_late_replayable || st.replayable_late_cits == 0 {
        continue
      }
      let rcits = shifted_rows[st.row_idx].citation_results
      let pt = post_batch[st.row_idx]
      let t_idx = pt.trajectory.turns[st.turn_pos - 1].turn_index
      let kept : Array[AnswerCitation] = []
      let mut any_deferred_here = false
      for tm in pt.provenance.turn_meta {
        if tm.turn_index != t_idx {
          continue
        }
        for ci = 0; ci < tm.citations.length(); ci = ci + 1 {
          let cit = tm.citations[ci]
          let cit_pos = ci + 1
          let mut claim_late = false
          for cr in rcits {
            if cr.turn_pos == st.turn_pos &&
              cr.citation_pos == cit_pos &&
              cr.status is Failed("R08-FUTURE-EVIDENCE") {
              claim_late = true
              break
            }
          }
          if claim_late {
            any_deferred_here = true
            deferred_clms = deferred_clms + 1
            deferred_cits = deferred_cits + cit.call_ids.length()
          } else {
            kept.push(cit)
          }
        }
      }
      if any_deferred_here {
        if kept.is_empty() {
          abstained = abstained + 1
        }
        post_batch[st.row_idx] = abstain_assistant_turn(pt, st.turn_pos, kept)
      }
    }
    let (r_post, post_rows, _) = audit_provenance_batch_detailed(
      post_batch,
      config=cfg,
    )
    let (ready_c, rem_blocked_c) = count_claim_readiness(post_batch, post_rows)
    let rescued_c = if ready_c > base_ready_claims {
      ready_c - base_ready_claims
    } else {
      0
    }
    waits.sort()
    let unv_dedup = orig_unv_total + deferred_cits
    raw_policies.push({
      policy_id: "delay_claim_on_partial_" + cap.to_string() + "ms",
      family: "delay_claim_on_partial",
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      evaluation_scope,
      budget_source: "fixed_cap",
      budget_window_mode: "fixed",
      eval_row_count: n_rows,
      eval_answers: answers,
      eval_total_citations: total_cits,
      observed_verdict: obs_verdict,
      projected_verdict: if r_post.verdict is Go &&
        deferred_clms == 0 &&
        abstained == 0 &&
        unrep_total == 0 {
        "GO"
      } else {
        "HOLD"
      },
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(
        r_post.summary.verified_citations,
        total_cits,
      ),
      late_evidence: count_late_in_report(r_post),
      abstention_rate_bps: ratio_bps(abstained, answers),
      abstained_answers: abstained,
      ready_claims: ready_c,
      blocked_claims: rem_blocked_c + deferred_clms,
      rescued_claims: rescued_c,
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: 0,
      timeout_cost_ms: timeout_cost,
      residual_violations: r_post.p0_count,
      unverifiable_count: if unv_dedup <= total_cits {
        unv_dedup
      } else {
        total_cits
      },
      original_unverifiable_citations: orig_unv_total,
      deferred_citations: deferred_cits,
      deferred_claims: deferred_clms,
      unreplayable_late_citations: unrep_total,
      pareto_optimal: false,
    })
  }

  // 8. timeout_then_retry (strictly UNVERIFIABLE without re-executing tools/LLM)
  for cap in [500L, 2000L] {
    let waits : Array[Int64] = []
    let mut retries = 0
    let mut timeout_cost = 0L
    for st in answer_stats {
      let late_cnt = st.replayable_late_cits + st.unreplayable_late_cits
      if late_cnt > 0 &&
        (st.needed_wait_ms > cap || st.unreplayable_late_cits > 0) {
        retries = retries + late_cnt
        timeout_cost = timeout_cost + cap
        waits.push(cap)
      } else if st.needed_wait_ms > 0L && st.all_late_replayable {
        waits.push(st.needed_wait_ms)
      } else {
        waits.push(0L)
      }
    }
    waits.sort()
    let unv_bounded = if orig_unv_total + retries <= total_cits {
      orig_unv_total + retries
    } else {
      total_cits
    }
    raw_policies.push({
      policy_id: "timeout_then_retry_" + cap.to_string() + "ms",
      family: "timeout_then_retry",
      budget_ms: cap,
      epistemic_class: "unverifiable_requires_rerun",
      evaluation_scope,
      budget_source: "fixed_cap",
      budget_window_mode: "fixed",
      eval_row_count: n_rows,
      eval_answers: answers,
      eval_total_citations: total_cits,
      observed_verdict: obs_verdict,
      projected_verdict: "HOLD",
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(
        base_audit.summary.verified_citations,
        total_cits,
      ),
      late_evidence: base_late_edges,
      abstention_rate_bps: 0,
      abstained_answers: 0,
      ready_claims: base_ready_claims,
      blocked_claims: base_blocked_claims,
      rescued_claims: 0,
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: retries,
      timeout_cost_ms: timeout_cost,
      residual_violations: base_audit.p0_count,
      unverifiable_count: unv_bounded,
      original_unverifiable_citations: orig_unv_total,
      deferred_citations: 0,
      deferred_claims: 0,
      unreplayable_late_citations: base_unrep_late,
      pareto_optimal: false,
    })
  }

  let eligible = fn(p : PolicyMetricRow) -> Bool {
    p.epistemic_class != "unverifiable_requires_rerun" &&
    (
      p.family != "percentile_budget" ||
      (
        p.evaluation_scope == "holdout_eval" &&
        p.budget_window_mode == "chronological_holdout"
      )
    )
  }
  let policies : Array[PolicyMetricRow] = []
  let frontier_ids : Array[String] = []
  for i = 0; i < raw_policies.length(); i = i + 1 {
    let p = raw_policies[i]
    let mut is_pareto = eligible(p)
    if is_pareto {
      for j = 0; j < raw_policies.length(); j = j + 1 {
        if i == j {
          continue
        }
        let q = raw_policies[j]
        if !eligible(q) {
          continue
        }
        if dominates(q, p) {
          is_pareto = false
          break
        }
      }
    }
    if is_pareto {
      frontier_ids.push(p.policy_id)
    }
    policies.push({ ..p, pareto_optimal: is_pareto, })
  }
  (
    base_audit, policies, frontier_ids, obs_p50, obs_p95, obs_p99, answers, total_cits,
  )
}

///|
/// Upgraded multi-policy counterfactual simulator comparing all 8 strategies on
/// a single coherent `full_batch_evaluation` cohort AND computing a strictly
/// non-overlapping chronological `holdout_evaluation` cohort when
/// `train_max_complete < eval_min_complete`.
/// Top-level `policies` ALWAYS equals `full_batch_evaluation.policies` so no
/// mixed-cohort comparison can ever occur.
pub fn compare_policies_jsonl(
  input : String,
) -> Result[PolicyComparisonReport, String] {
  let items = match parse_policy_batch(input) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let cfg = ProvenanceConfig::strict()
  let n = items.length()
  let mut split_independent = false
  let mut split_status = "in_sample_single_row_not_independent"
  let mut split_reason = "single_row_batch"
  let mut train_items : Array[ProvenanceTrajectory] = []
  let mut eval_items : Array[ProvenanceTrajectory] = []
  let mut frozen_p90 = 0L
  let mut frozen_p95 = 0L
  let mut train_answers = 0
  let mut eval_answers = 0
  let mut eval_total_cits = 0
  let mut eval_obs_verdict = ""
  let mut eval_obs_p0 = 0
  let mut holdout_policies : Array[PolicyMetricRow] = []
  let mut holdout_frontier : Array[String] = []

  if n >= 2 {
    let bounds : Array[(AuditInstant, AuditInstant, Bool, Int32)] = []
    for i = 0; i < n; i = i + 1 {
      let (lo, hi, ok) = row_complete_time_bounds(items[i])
      bounds.push((lo, hi, ok, i))
    }
    bounds.sort_by(fn(a, b) {
      if a.2 != b.2 {
        if a.2 {
          -1
        } else {
          1
        }
      } else if a.0 == b.0 {
        if a.1 == b.1 {
          a.3.compare(b.3)
        } else {
          Compare::compare(a.1, b.1)
        }
      } else {
        Compare::compare(a.0, b.0)
      }
    })
    let train_cnt = (n + 1) / 2
    train_items = []
    eval_items = []
    for i = 0; i < n; i = i + 1 {
      let orig_idx = bounds[i].3
      if i < train_cnt {
        train_items.push(items[orig_idx])
      } else {
        eval_items.push(items[orig_idx])
      }
    }
    let (ind, st, reason) = validate_chronological_window(
      train_items, eval_items,
    )
    split_independent = ind
    split_status = st
    split_reason = reason
    if split_independent {
      let (_, tr_rows, tr_dup) = audit_provenance_batch_detailed(
        train_items,
        config=cfg,
      )
      let (_, tr_waits, _, tr_ans) = build_answer_timings(
        train_items, tr_rows, tr_dup, cfg,
      )
      train_answers = tr_ans
      let sw = tr_waits.copy()
      sw.sort()
      frozen_p90 = nearest_rank_percentile(sw, 90)
      frozen_p95 = nearest_rank_percentile(sw, 95)
      let (e_base, h_pols, h_front, _, _, _, e_ans, e_cits) = evaluate_policy_suite(
        eval_items,
        "holdout_eval",
        Some(
          (
            frozen_p90, frozen_p95, "chronological_holdout", "frozen_train_window",
          ),
        ),
      )
      eval_answers = e_ans
      eval_total_cits = e_cits
      eval_obs_verdict = if e_base.verdict is Go { "GO" } else { "HOLD" }
      eval_obs_p0 = e_base.p0_count
      holdout_policies = h_pols
      holdout_frontier = h_front
    }
  }

  let full_pct_override : (Int64, Int64, String, String)? = if split_independent {
    Some(
      (
        frozen_p90, frozen_p95, "full_batch_replay_with_frozen_train_budget", "frozen_train_window",
      ),
    )
  } else {
    None
  }
  let (
    base_audit,
    full_policies_raw,
    full_frontier,
    obs_p50,
    obs_p95,
    obs_p99,
    answers,
    total_cits,
  ) = evaluate_policy_suite(items, "full_batch", full_pct_override)
  let full_policies : Array[PolicyMetricRow] = []
  for p in full_policies_raw {
    if p.family == "percentile_budget" && !split_independent {
      full_policies.push({
        ..p,
        budget_window_mode: split_status,
        pareto_optimal: false,
      })
    } else {
      full_policies.push(p)
    }
  }
  let obs_verdict = if base_audit.verdict is Go { "GO" } else { "HOLD" }
  let budget_summary = if split_independent {
    "full_batch_replay_with_frozen_train_budget"
  } else {
    split_status
  }
  let full_cohort : PolicyEvaluationCohort = {
    evaluation_scope: "full_batch",
    row_count: n,
    answers,
    total_citations: total_cits,
    observed_verdict: obs_verdict,
    observed_p0: base_audit.p0_count,
    budget_source_summary: budget_summary,
    policies: full_policies,
    pareto_frontier_ids: full_frontier,
  }
  Ok({
    wait_semantics: "partial_delivery",
    rows: n,
    answers,
    total_citations: total_cits,
    observed_verdict: obs_verdict,
    observed_p0: base_audit.p0_count,
    simulation_only: true,
    policies: full_policies,
    pareto_frontier_ids: full_frontier,
    observed_latency_p50_ms: obs_p50,
    observed_latency_p95_ms: obs_p95,
    observed_latency_p99_ms: obs_p99,
    percentile_budget_window_mode: split_status,
    full_batch_evaluation: full_cohort,
    holdout_evaluation: {
      evaluation_scope: "holdout_eval",
      split_independent,
      temporal_non_overlap: split_independent,
      statistical_independence_proven: false,
      split_status,
      split_validation_reason: split_reason,
      train_row_count: train_items.length(),
      eval_row_count: eval_items.length(),
      train_answers,
      eval_answers,
      eval_total_citations: eval_total_cits,
      eval_observed_verdict: eval_obs_verdict,
      eval_observed_p0: eval_obs_p0,
      frozen_p90_budget_ms: frozen_p90,
      frozen_p95_budget_ms: frozen_p95,
      policies: holdout_policies,
      pareto_frontier_ids: holdout_frontier,
    },
  })
}

///|
/// Explicit separate history / evaluation split API: validates strict complete
/// chronological non-overlap (`train_max < eval_min`) using the EXACT SAME
/// `validate_chronological_window` helper as `compare_policies_jsonl`.
/// When invalid (identical, overlapping, reverse, or incomplete timestamps),
/// marks `split_independent = false` and excludes percentile policies from the
/// Pareto frontier.
pub fn compare_policies_split_jsonl(
  history_jsonl : String,
  eval_jsonl : String,
) -> Result[PolicyComparisonReport, String] {
  let train_items = match parse_policy_batch(history_jsonl) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let eval_items = match parse_policy_batch(eval_jsonl) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let (split_independent, split_status, split_reason) = validate_chronological_window(
    train_items, eval_items,
  )
  let cfg = ProvenanceConfig::strict()
  let (_, tr_rows, tr_dup) = audit_provenance_batch_detailed(
    train_items,
    config=cfg,
  )
  let (_, tr_waits, _, tr_ans) = build_answer_timings(
    train_items, tr_rows, tr_dup, cfg,
  )
  let sw = tr_waits.copy()
  sw.sort()
  let frozen_p90 = nearest_rank_percentile(sw, 90)
  let frozen_p95 = nearest_rank_percentile(sw, 95)
  let pct_mode = if split_independent {
    "chronological_holdout"
  } else {
    split_status
  }
  let (
    base_audit,
    policies,
    frontier_ids,
    obs_p50,
    obs_p95,
    obs_p99,
    eval_ans,
    eval_cits,
  ) = evaluate_policy_suite(
    eval_items,
    "holdout_eval",
    Some((frozen_p90, frozen_p95, pct_mode, "frozen_train_window")),
  )
  let obs_verdict = if base_audit.verdict is Go { "GO" } else { "HOLD" }
  let cohort : PolicyEvaluationCohort = {
    evaluation_scope: "holdout_eval",
    row_count: eval_items.length(),
    answers: eval_ans,
    total_citations: eval_cits,
    observed_verdict: obs_verdict,
    observed_p0: base_audit.p0_count,
    budget_source_summary: pct_mode,
    policies,
    pareto_frontier_ids: frontier_ids,
  }
  Ok({
    wait_semantics: "partial_delivery",
    rows: eval_items.length(),
    answers: eval_ans,
    total_citations: eval_cits,
    observed_verdict: obs_verdict,
    observed_p0: base_audit.p0_count,
    simulation_only: true,
    policies,
    pareto_frontier_ids: frontier_ids,
    observed_latency_p50_ms: obs_p50,
    observed_latency_p95_ms: obs_p95,
    observed_latency_p99_ms: obs_p99,
    percentile_budget_window_mode: split_status,
    full_batch_evaluation: cohort,
    holdout_evaluation: {
      evaluation_scope: "holdout_eval",
      split_independent,
      temporal_non_overlap: split_independent,
      statistical_independence_proven: false,
      split_status,
      split_validation_reason: split_reason,
      train_row_count: train_items.length(),
      eval_row_count: eval_items.length(),
      train_answers: tr_ans,
      eval_answers: eval_ans,
      eval_total_citations: eval_cits,
      eval_observed_verdict: obs_verdict,
      eval_observed_p0: base_audit.p0_count,
      frozen_p90_budget_ms: frozen_p90,
      frozen_p95_budget_ms: frozen_p95,
      policies,
      pareto_frontier_ids: frontier_ids,
    },
  })
}
