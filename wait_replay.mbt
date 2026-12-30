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
  observed_verdict : String
  projected_verdict : String
  cannot_override_observed_hold : Bool
  evidence_coverage_bps : Int32
  late_evidence : Int32
  abstention_rate_bps : Int32
  latency_p50_ms : Int64
  latency_p95_ms : Int64
  latency_p99_ms : Int64
  retry_cost : Int32
  timeout_cost_ms : Int64
  residual_violations : Int32
  unverifiable_count : Int32
  pareto_optimal : Bool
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
priv struct AnswerCiteTiming {
  row_idx : Int32
  turn_pos : Int32
  early_cits : Int32
  late_cits : Int32
  needed_wait_ms : Int64
  replayable : Bool
  max_wait_allowed : Bool
  wait_stamp : String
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
/// Upgraded multi-policy counterfactual simulator comparing all 7 strategies:
/// `immediate_answer`, `fixed_wait`, `wait_all_required`, `percentile_budget`,
/// `abstain_on_timeout`, `delay_claim_on_partial`, and `timeout_then_retry`.
/// Computes exact integer nearest-rank P50/P95/P99 latencies and Pareto frontier
/// over verifiable policies. Never echoes raw IDs, text, or absolute timestamps.
pub fn compare_policies_jsonl(
  input : String,
) -> Result[PolicyComparisonReport, String] {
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

  // Baseline real strict audit (immutable observed truth)
  let base_audit = audit_provenance_trajectories(items, config=cfg)
  let obs_verdict = if base_audit.verdict is Go { "GO" } else { "HOLD" }
  let obs_p0 = base_audit.p0_count
  let total_cits = base_audit.summary.total_citations

  let mut non_timing_p0 = 0
  for f in base_audit.findings {
    if f.severity is P0Critical && f.rule_id != "R08-FUTURE-EVIDENCE" {
      non_timing_p0 = non_timing_p0 + 1
    }
  }

  // Collect per-answer timing statistics and replay plans
  let answer_stats : Array[AnswerCiteTiming] = []
  let observed_waits : Array[Int64] = []
  let mut answers = 0
  let mut max_needed_ms = 0L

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
    for k, t in turns {
      if t.role != "assistant" {
        continue
      }
      answers = answers + 1
      let refs = if ambiguous {
        []
      } else {
        cites.get(t.turn_index).unwrap_or([])
      }
      let (decision, stamp) = plan_wait(i + 1, k, turns, refs, sources)
      let mut early_c = 0
      let mut late_c = 0
      let mut ans_max_ms = 0L
      match parse_audit_instant(t.timestamp) {
        Ok(now) =>
          for c in refs {
            for cid in c.call_ids {
              match sources.get(cid) {
                Some(src) =>
                  if src.at <= now {
                    early_c = early_c + 1
                  } else {
                    late_c = late_c + 1
                    let d = src.at.ceil_delta(now)
                    if d > ans_max_ms {
                      ans_max_ms = d
                    }
                  }
                None => ()
              }
            }
          }
        Err(_) => ()
      }
      let wait_ms = if stamp != "" {
        decision.wait_ms.to_int64()
      } else {
        ans_max_ms
      }
      if wait_ms > 0L {
        observed_waits.push(wait_ms)
        if wait_ms > max_needed_ms {
          max_needed_ms = wait_ms
        }
      }
      answer_stats.push({
        row_idx: i,
        turn_pos: k + 1,
        early_cits: early_c,
        late_cits: late_c,
        needed_wait_ms: wait_ms,
        replayable: stamp != "",
        max_wait_allowed: stamp != "",
        wait_stamp: stamp,
      })
    }
  }

  let sorted_obs = observed_waits.copy()
  sorted_obs.sort()
  let obs_p50 = nearest_rank_percentile(sorted_obs, 50)
  let obs_p90 = nearest_rank_percentile(sorted_obs, 90)
  let obs_p95 = nearest_rank_percentile(sorted_obs, 95)
  let obs_p99 = nearest_rank_percentile(sorted_obs, 99)

  // Observed baseline latency (immediate answer adds 0 wait)
  let mut base_late_edges = 0
  for edge in base_audit.citation_results {
    if edge.status is Failed("R08-FUTURE-EVIDENCE") {
      base_late_edges = base_late_edges + 1
    }
  }
  let raw_policies : Array[PolicyMetricRow] = []

  // 1. immediate_answer (strictly observed)
  raw_policies.push({
    policy_id: "immediate_answer",
    family: "immediate_answer",
    budget_ms: 0L,
    epistemic_class: "observed",
    observed_verdict: obs_verdict,
    projected_verdict: obs_verdict,
    cannot_override_observed_hold: true,
    evidence_coverage_bps: ratio_bps(
      base_audit.summary.verified_citations,
      total_cits,
    ),
    late_evidence: base_late_edges,
    abstention_rate_bps: 0,
    latency_p50_ms: 0L,
    latency_p95_ms: 0L,
    latency_p99_ms: 0L,
    retry_cost: 0,
    timeout_cost_ms: 0L,
    residual_violations: base_audit.p0_count,
    unverifiable_count: base_audit.summary.unverifiable_citations,
    pareto_optimal: false,
  })

  let eval_fixed_wait = fn(
    policy_id : String,
    family : String,
    cap : Int64,
  ) -> PolicyMetricRow {
    let batch : Array[ProvenanceTrajectory] = []
    let turns_by_row : Array[Array[Turn]] = []
    for pt in items {
      turns_by_row.push(pt.trajectory.turns.copy())
    }
    let waits : Array[Int64] = []
    let mut timeout_cost = 0L
    for st in answer_stats {
      if st.replayable && st.needed_wait_ms > 0L {
        if st.needed_wait_ms <= cap {
          let k = st.turn_pos - 1
          turns_by_row[st.row_idx][k] = {
            ..turns_by_row[st.row_idx][k],
            timestamp: st.wait_stamp,
          }
          waits.push(st.needed_wait_ms)
        } else {
          timeout_cost = timeout_cost + cap
          waits.push(cap)
        }
      } else {
        waits.push(0L)
      }
    }
    for i, pt in items {
      batch.push({
        ..pt,
        trajectory: { ..pt.trajectory, turns: turns_by_row[i], },
      })
    }
    let r = audit_provenance_trajectories(batch, config=cfg)
    let mut late = 0
    for edge in r.citation_results {
      if edge.status is Failed("R08-FUTURE-EVIDENCE") {
        late = late + 1
      }
    }
    waits.sort()
    {
      policy_id,
      family,
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      observed_verdict: obs_verdict,
      projected_verdict: if r.verdict is Go {
        "GO"
      } else {
        "HOLD"
      },
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(r.summary.verified_citations, total_cits),
      late_evidence: late,
      abstention_rate_bps: 0,
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: 0,
      timeout_cost_ms: timeout_cost,
      residual_violations: r.p0_count,
      unverifiable_count: r.summary.unverifiable_citations,
      pareto_optimal: false,
    }
  }

  // 2. fixed_wait
  for cap in [100L, 500L, 2000L, 10000L, 60000L] {
    raw_policies.push(
      eval_fixed_wait("fixed_wait_" + cap.to_string() + "ms", "fixed_wait", cap),
    )
  }

  // 3. wait_all_required (bounded by observed max needed wait, capped at 60s)
  let wait_all_cap = if max_needed_ms > 60000L { 60000L } else { max_needed_ms }
  raw_policies.push(
    eval_fixed_wait("wait_all_required", "wait_all_required", wait_all_cap),
  )

  // 4. percentile_budget (from observed historical latency distribution)
  raw_policies.push(
    eval_fixed_wait("percentile_budget_p90", "percentile_budget", obs_p90),
  )
  raw_policies.push(
    eval_fixed_wait("percentile_budget_p95", "percentile_budget", obs_p95),
  )

  // 5. abstain_on_timeout (abstain from answering if any required evidence misses cap)
  for cap in [500L, 2000L, 10000L] {
    let waits : Array[Int64] = []
    let mut abstained = 0
    let mut covered_cits = 0
    let residual_late = 0
    let mut timeout_cost = 0L
    for st in answer_stats {
      if st.late_cits == 0 {
        waits.push(0L)
        covered_cits = covered_cits + st.early_cits
      } else if st.max_wait_allowed && st.needed_wait_ms <= cap {
        waits.push(st.needed_wait_ms)
        covered_cits = covered_cits + st.early_cits + st.late_cits
      } else {
        abstained = abstained + 1
        timeout_cost = timeout_cost + cap
        waits.push(cap)
        // Abstaining avoids asserting late claims, but never removes non-timing P0s
      }
    }
    waits.sort()
    let resid_p0 = non_timing_p0 + residual_late
    raw_policies.push({
      policy_id: "abstain_on_timeout_" + cap.to_string() + "ms",
      family: "abstain_on_timeout",
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      observed_verdict: obs_verdict,
      projected_verdict: if resid_p0 == 0 && abstained == 0 {
        "GO"
      } else {
        "HOLD"
      },
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(covered_cits, total_cits),
      late_evidence: residual_late,
      abstention_rate_bps: ratio_bps(abstained, answers),
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: 0,
      timeout_cost_ms: timeout_cost,
      residual_violations: resid_p0,
      unverifiable_count: base_audit.summary.unverifiable_citations,
      pareto_optimal: false,
    })
  }

  // 6. delay_claim_on_partial (deliver verified early claims immediately; defer only late claims)
  for cap in [500L, 2000L] {
    let waits : Array[Int64] = []
    let mut deferred_full = 0
    let mut covered_cits = 0
    let mut timeout_cost = 0L
    for st in answer_stats {
      if st.late_cits == 0 {
        waits.push(0L)
        covered_cits = covered_cits + st.early_cits
      } else if st.max_wait_allowed && st.needed_wait_ms <= cap {
        waits.push(st.needed_wait_ms)
        covered_cits = covered_cits + st.early_cits + st.late_cits
      } else {
        // Early claims remain usable; only late claims are deferred
        covered_cits = covered_cits + st.early_cits
        if st.early_cits == 0 {
          deferred_full = deferred_full + 1
        }
        timeout_cost = timeout_cost + cap
        waits.push(cap)
      }
    }
    waits.sort()
    raw_policies.push({
      policy_id: "delay_claim_on_partial_" + cap.to_string() + "ms",
      family: "delay_claim_on_partial",
      budget_ms: cap,
      epistemic_class: "counterfactual_estimate",
      observed_verdict: obs_verdict,
      projected_verdict: "HOLD",
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(covered_cits, total_cits),
      late_evidence: 0,
      abstention_rate_bps: ratio_bps(deferred_full, answers),
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: 0,
      timeout_cost_ms: timeout_cost,
      residual_violations: non_timing_p0,
      unverifiable_count: base_audit.summary.unverifiable_citations +
      (total_cits - covered_cits),
      pareto_optimal: false,
    })
  }

  // 7. timeout_then_retry (strictly UNVERIFIABLE without re-executing tools/LLM)
  for cap in [500L, 2000L] {
    let waits : Array[Int64] = []
    let mut retries = 0
    let mut timeout_cost = 0L
    for st in answer_stats {
      if st.late_cits > 0 && st.needed_wait_ms > cap {
        retries = retries + st.late_cits
        timeout_cost = timeout_cost + cap
        waits.push(cap)
      } else if st.needed_wait_ms > 0L && st.max_wait_allowed {
        waits.push(st.needed_wait_ms)
      } else {
        waits.push(0L)
      }
    }
    waits.sort()
    raw_policies.push({
      policy_id: "timeout_then_retry_" + cap.to_string() + "ms",
      family: "timeout_then_retry",
      budget_ms: cap,
      epistemic_class: "unverifiable_requires_rerun",
      observed_verdict: obs_verdict,
      projected_verdict: "HOLD",
      cannot_override_observed_hold: true,
      evidence_coverage_bps: ratio_bps(
        base_audit.summary.verified_citations,
        total_cits,
      ),
      late_evidence: base_late_edges,
      abstention_rate_bps: 0,
      latency_p50_ms: nearest_rank_percentile(waits, 50),
      latency_p95_ms: nearest_rank_percentile(waits, 95),
      latency_p99_ms: nearest_rank_percentile(waits, 99),
      retry_cost: retries,
      timeout_cost_ms: timeout_cost,
      residual_violations: base_audit.p0_count,
      unverifiable_count: base_audit.summary.unverifiable_citations + retries,
      pareto_optimal: false,
    })
  }

  // Compute exact Pareto frontier ONLY across verifiable policies
  // (never allow `unverifiable_requires_rerun` to claim Pareto optimality)
  let policies : Array[PolicyMetricRow] = []
  let frontier_ids : Array[String] = []
  for i = 0; i < raw_policies.length(); i = i + 1 {
    let p = raw_policies[i]
    let mut is_pareto = p.epistemic_class != "unverifiable_requires_rerun"
    if is_pareto {
      for j = 0; j < raw_policies.length(); j = j + 1 {
        if i == j {
          continue
        }
        let q = raw_policies[j]
        if q.epistemic_class == "unverifiable_requires_rerun" {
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

  Ok({
    rows: items.length(),
    answers,
    total_citations: total_cits,
    observed_verdict: obs_verdict,
    observed_p0: obs_p0,
    simulation_only: true,
    policies,
    pareto_frontier_ids: frontier_ids,
    observed_latency_p50_ms: obs_p50,
    observed_latency_p95_ms: obs_p95,
    observed_latency_p99_ms: obs_p99,
  })
}
