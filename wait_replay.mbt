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
