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
/// Compare fixed wait caps for direct async citations. Each answer either waits
/// until all declared results arrive, or stays unchanged. The zero-cap row is
/// always the original verdict. No input IDs, text or absolute timestamps escape.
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
  budget_window_mode : String
  observed_verdict : String
  projected_verdict : String
  cannot_override_observed_hold : Bool
  evidence_coverage_bps : Int32
  late_evidence : Int32
  abstention_rate_bps : Int32
  abstained_answers : Int32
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
/// Independent chronological holdout evaluation where ALL candidate policies
/// are scored against the exact same held-out evaluation rows using frozen
/// budgets estimated ONLY from the strictly earlier training window.
#derive(ToJson, Eq, Debug)
pub struct HoldoutEvaluation {
  split_independent : Bool
  split_status : String
  train_row_count : Int32
  eval_row_count : Int32
  train_answers : Int32
  eval_answers : Int32
  eval_total_citations : Int32
  frozen_p90_budget_ms : Int64
  frozen_p95_budget_ms : Int64
  policies : Array[PolicyMetricRow]
  pareto_frontier_ids : Array[String]
}

///|
#derive(ToJson, Eq, Debug)
pub struct PolicyComparisonReport {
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
  next_turn_instant : AuditInstant?
}

///|
fn row_time_bounds(pt : ProvenanceTrajectory) -> (Int64, Int64, Bool) {
  let mut lo = 9223372036854775807L
  let mut hi = -9223372036854775808L
  let mut found = false
  for t in pt.trajectory.turns {
    match parse_audit_instant(t.timestamp) {
      Ok(inst) => {
        found = true
        if inst.ms < lo {
          lo = inst.ms
        }
        if inst.ms > hi {
          hi = inst.ms
        }
      }
      Err(_) => ()
    }
  }
  (lo, hi, found)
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
      let (decision, stamp) = plan_wait(i + 1, k, turns, refs, sources)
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
        next_turn_instant: next_inst,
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
/// Core evaluator: scores ALL 7 strategy families on `items` using real
/// in-memory strict re-audits (zero manual P0 subtraction!).
/// When `pct_override` is `Some((p90, p95, mode))`, percentile_budget uses
/// those frozen budgets directly against `items` so holdout comparisons use
/// identical denominators across every single policy.
fn evaluate_policy_suite(
  items : Array[ProvenanceTrajectory],
  pct_override : (Int64, Int64, String)?,
) -> (
  ProvenanceAuditReport,
  Array[PolicyMetricRow],
  Array[String],
  Int64,
  Int64,
  Int64,
  Int32,
  Int32,
  String,
) {
  let cfg = ProvenanceConfig::strict()
  let (base_audit, per_row, dup_global) = audit_provenance_batch_detailed(
    items,
    config=cfg,
  )
  let obs_verdict = if base_audit.verdict is Go { "GO" } else { "HOLD" }
  let total_cits = base_audit.summary.total_citations
  let orig_unv_total = base_audit.summary.unverifiable_citations
  let (answer_stats, observed_waits, max_needed_ms, answers) = build_answer_timings(
    items, per_row, dup_global, cfg,
  )
  let sorted_obs = observed_waits.copy()
  sorted_obs.sort()
  let obs_p50 = nearest_rank_percentile(sorted_obs, 50)
  let obs_p90 = nearest_rank_percentile(sorted_obs, 90)
  let obs_p95 = nearest_rank_percentile(sorted_obs, 95)
  let obs_p99 = nearest_rank_percentile(sorted_obs, 99)

  let (pct_p90, pct_p95, pct_mode) = match pct_override {
    Some(v) => v
    None => (obs_p90, obs_p95, "in_sample_single_row_not_independent")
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
    budget_window_mode: "observed",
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

  // Advance every wait-eligible answer up to min(max_late_at, t_ans + cap),
  // bounded by the next turn timestamp, and run a FULL REAL strict re-audit!
  // On partial delivery (e.g. +200ms and +2000ms at cap=500ms), advancing to
  // +500ms resolves the +200ms citation and leaves the +2000ms citation late.
  let run_shifted_batch = fn(
    cap : Int64,
  ) -> (
    Array[ProvenanceTrajectory],
    ProvenanceAuditReport,
    Array[BatchRowProvenanceResult],
    Array[Int64],
    Int64,
    Int32,
  ) {
    let turns_by_row : Array[Array[Turn]] = []
    for pt in items {
      turns_by_row.push(pt.trajectory.turns.copy())
    }
    let waits : Array[Int64] = []
    let mut timeout_cost = 0L
    let mut unrep_total = 0
    for st in answer_stats {
      unrep_total = unrep_total + st.unreplayable_late_cits
      if st.all_late_replayable && st.needed_wait_ms > 0L && cap > 0L {
        match (st.ans_instant, st.latest_instant) {
          (Some(t_ans), Some(t_late)) => {
            let cap_inst = t_ans.add_millis(cap)
            let timed_out = t_late > cap_inst
            let target = if timed_out { cap_inst } else { t_late }
            let blocked_by_next = match st.next_turn_instant {
              Some(t_next) => target >= t_next
              None => false
            }
            if blocked_by_next {
              waits.push(0L)
            } else {
              let k = st.turn_pos - 1
              turns_by_row[st.row_idx][k] = {
                ..turns_by_row[st.row_idx][k],
                timestamp: target.to_iso8601_utc(),
              }
              let waited = target.ceil_delta(t_ans)
              waits.push(if waited > 0L { waited } else { 0L })
              if timed_out {
                timeout_cost = timeout_cost + cap
              }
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
    (batch, r, r_rows, waits, timeout_cost, unrep_total)
  }

  let count_late_in_report = fn(r : ProvenanceAuditReport) -> Int32 {
    let mut late = 0
    for edge in r.citation_results {
      if edge.status is Failed("R08-FUTURE-EVIDENCE") {
        late = late + 1
      }
    }
    late
  }

  let eval_fixed_wait = fn(
    policy_id : String,
    family : String,
    cap : Int64,
    window_mode : String,
  ) -> PolicyMetricRow {
    let (_, r, _, waits, timeout_cost, unrep_total) = run_shifted_batch(cap)
    waits.sort()
    {
      policy_id,
      family,
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      budget_window_mode: window_mode,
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

  // 2. fixed_wait
  for cap in [100L, 500L, 2000L, 10000L, 60000L] {
    raw_policies.push(
      eval_fixed_wait(
        "fixed_wait_" + cap.to_string() + "ms",
        "fixed_wait",
        cap,
        "fixed",
      ),
    )
  }

  // 3. wait_all_required
  let wait_all_cap = if max_needed_ms > 60000L { 60000L } else { max_needed_ms }
  raw_policies.push(
    eval_fixed_wait(
      "wait_all_required", "wait_all_required", wait_all_cap, "fixed",
    ),
  )

  // 4. percentile_budget
  raw_policies.push(
    eval_fixed_wait(
      "percentile_budget_p90", "percentile_budget", pct_p90, pct_mode,
    ),
  )
  raw_policies.push(
    eval_fixed_wait(
      "percentile_budget_p95", "percentile_budget", pct_p95, pct_mode,
    ),
  )

  // 5. abstain_on_timeout (REAL in-memory re-audit; abstained answer turns become role="tool"
  //    so all tool calls remain audited for PII / R05 / R01 / R02!)
  for cap in [500L, 2000L, 10000L] {
    let (shifted, _, shifted_rows, waits, timeout_cost, unrep_total) = run_shifted_batch(
      cap,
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
    let r_post = audit_provenance_trajectories(post_batch, config=cfg)
    waits.sort()
    let unv_dedup = orig_unv_total + deferred_cits
    raw_policies.push({
      policy_id: "abstain_on_timeout_" + cap.to_string() + "ms",
      family: "abstain_on_timeout",
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      budget_window_mode: "fixed",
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

  // 6. delay_claim_on_partial (ATOMIC claim-level filtering + REAL in-memory re-audit!
  //    A single claim with multiple call_ids is NEVER split. Clean inputs with zero
  //    deferred claims return GO rather than a hardcoded HOLD!)
  for cap in [500L, 2000L] {
    let (shifted, _, shifted_rows, waits, timeout_cost, unrep_total) = run_shifted_batch(
      cap,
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
    let r_post = audit_provenance_trajectories(post_batch, config=cfg)
    waits.sort()
    let unv_dedup = orig_unv_total + deferred_cits
    raw_policies.push({
      policy_id: "delay_claim_on_partial_" + cap.to_string() + "ms",
      family: "delay_claim_on_partial",
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      budget_window_mode: "fixed",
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

  // 7. timeout_then_retry (strictly UNVERIFIABLE without re-executing tools/LLM)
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
      budget_window_mode: "fixed",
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
    p.budget_window_mode != "in_sample_single_row_not_independent" &&
    p.budget_window_mode != "non_independent_overlap_or_tie"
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
    pct_mode,
  )
}

///|
/// Upgraded multi-policy counterfactual simulator comparing all 7 strategies on
/// full-batch replay AND computing a strictly independent chronological holdout
/// evaluation when `train_max_ts < eval_min_ts` (zero overlap/ties).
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
  let mut train_items : Array[ProvenanceTrajectory] = []
  let mut eval_items : Array[ProvenanceTrajectory] = []
  let mut frozen_p90 = 0L
  let mut frozen_p95 = 0L
  let mut train_answers = 0
  let mut eval_answers = 0
  let mut eval_total_cits = 0
  let mut holdout_policies : Array[PolicyMetricRow] = []
  let mut holdout_frontier : Array[String] = []

  if n >= 2 {
    let bounds : Array[(Int64, Int64, Bool, Int32)] = []
    let mut all_timed = true
    for i = 0; i < n; i = i + 1 {
      let (lo, hi, ok) = row_time_bounds(items[i])
      if !ok {
        all_timed = false
      }
      bounds.push((lo, hi, ok, i))
    }
    bounds.sort_by(fn(a, b) {
      if a.0 == b.0 {
        a.3.compare(b.3)
      } else {
        a.0.compare(b.0)
      }
    })
    let train_cnt = (n + 1) / 2
    let mut train_max = -9223372036854775808L
    let mut eval_min = 9223372036854775807L
    train_items = []
    eval_items = []
    for i = 0; i < n; i = i + 1 {
      let (_, hi, _, orig_idx) = bounds[i]
      let (lo, _, _, _) = bounds[i]
      if i < train_cnt {
        train_items.push(items[orig_idx])
        if hi > train_max {
          train_max = hi
        }
      } else {
        eval_items.push(items[orig_idx])
        if lo < eval_min {
          eval_min = lo
        }
      }
    }
    if all_timed && !eval_items.is_empty() && train_max < eval_min {
      split_independent = true
      split_status = "chronological_holdout"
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
      let (_, h_pols, h_front, _, _, _, e_ans, e_cits, _) = evaluate_policy_suite(
        eval_items,
        Some((frozen_p90, frozen_p95, "chronological_holdout")),
      )
      eval_answers = e_ans
      eval_total_cits = e_cits
      holdout_policies = h_pols
      holdout_frontier = h_front
    } else {
      split_status = "non_independent_overlap_or_tie"
    }
  }

  let (
    base_audit,
    full_policies,
    full_frontier,
    obs_p50,
    obs_p95,
    obs_p99,
    answers,
    total_cits,
    _,
  ) = evaluate_policy_suite(items, None)

  // Replace top-level percentile_budget rows with true independent holdout rows
  // when split is strictly non-overlapping; never mix train into holdout metrics!
  let policies : Array[PolicyMetricRow] = []
  let frontier_ids : Array[String] = []
  for p in full_policies {
    if p.family == "percentile_budget" {
      if split_independent {
        match
          holdout_policies
          .iter()
          .find_first(fn(hp) { hp.policy_id == p.policy_id }) {
          Some(hp) => policies.push({ ..hp, pareto_optimal: false, })
          None =>
            policies.push({
              ..p,
              budget_window_mode: split_status,
              pareto_optimal: false,
            })
        }
      } else {
        policies.push({
          ..p,
          budget_window_mode: split_status,
          pareto_optimal: false,
        })
      }
    } else {
      policies.push(p)
      if p.pareto_optimal && full_frontier.contains(p.policy_id) {
        frontier_ids.push(p.policy_id)
      }
    }
  }

  let obs_verdict = if base_audit.verdict is Go { "GO" } else { "HOLD" }
  Ok({
    rows: n,
    answers,
    total_citations: total_cits,
    observed_verdict: obs_verdict,
    observed_p0: base_audit.p0_count,
    simulation_only: true,
    policies,
    pareto_frontier_ids: frontier_ids,
    observed_latency_p50_ms: obs_p50,
    observed_latency_p95_ms: obs_p95,
    observed_latency_p99_ms: obs_p99,
    percentile_budget_window_mode: split_status,
    holdout_evaluation: {
      split_independent,
      split_status,
      train_row_count: train_items.length(),
      eval_row_count: eval_items.length(),
      train_answers,
      eval_answers,
      eval_total_citations: eval_total_cits,
      frozen_p90_budget_ms: frozen_p90,
      frozen_p95_budget_ms: frozen_p95,
      policies: holdout_policies,
      pareto_frontier_ids: holdout_frontier,
    },
  })
}

///|
/// Explicit separate history / evaluation split API: estimates frozen P90/P95
/// budgets strictly on `history_jsonl` and scores ALL candidate policies on
/// `eval_jsonl` with identical denominators.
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
  let (
    base_audit,
    policies,
    frontier_ids,
    obs_p50,
    obs_p95,
    obs_p99,
    eval_ans,
    eval_cits,
    _,
  ) = evaluate_policy_suite(
    eval_items,
    Some((frozen_p90, frozen_p95, "chronological_holdout")),
  )
  let obs_verdict = if base_audit.verdict is Go { "GO" } else { "HOLD" }
  Ok({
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
    percentile_budget_window_mode: "chronological_holdout",
    holdout_evaluation: {
      split_independent: true,
      split_status: "chronological_holdout",
      train_row_count: train_items.length(),
      eval_row_count: eval_items.length(),
      train_answers: tr_ans,
      eval_answers: eval_ans,
      eval_total_citations: eval_cits,
      frozen_p90_budget_ms: frozen_p90,
      frozen_p95_budget_ms: frozen_p95,
      policies,
      pareto_frontier_ids: frontier_ids,
    },
  })
}
