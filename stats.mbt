///|
/// Aggregated telemetry and quality statistics across a trajectory dataset.
#derive(Eq, Debug)
pub(all) struct DatasetStats {
  trajectory_count : Int32
  total_turns : Int32
  effective_user_turns : Int32
  success_calls : Int32
  partial_calls : Int32
  failed_calls : Int32
  unique_domains : Int32
  avg_call_latency_ms : Int64
  max_call_latency_ms : Int64
}

///|
/// Compute aggregate telemetry and latency statistics for a dataset of trajectories.
pub fn compute_stats(trajectories : Array[Trajectory]) -> DatasetStats {
  let mut total_turns = 0
  let mut effective_user_turns = 0
  let mut success_calls = 0
  let mut partial_calls = 0
  let mut failed_calls = 0
  let domains : Map[String, Bool] = Map([])
  let mut total_latency_ms = 0L
  let mut latency_samples = 0L
  let mut max_latency_ms = 0L

  for ti = 0; ti < trajectories.length(); ti = ti + 1 {
    let traj = trajectories[ti]
    for k = 0; k < traj.turns.length(); k = k + 1 {
      let turn = traj.turns[k]
      total_turns = total_turns + 1
      if turn.role == "user" && turn.content.trim().to_owned() != "" {
        effective_user_turns = effective_user_turns + 1
      }
      for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
        let tc = turn.tool_calls[ci]
        match tc.status {
          Success => {
            success_calls = success_calls + 1
            let h = extract_host(tc.url)
            if h != "" {
              domains.set(h, true)
            }
          }
          Partial => partial_calls = partial_calls + 1
          Failed => failed_calls = failed_calls + 1
        }
        match
          (parse_iso8601_ms(tc.started_at), parse_iso8601_ms(tc.finished_at)) {
          (Ok(s), Ok(e)) =>
            if e >= s {
              let d = e - s
              total_latency_ms = total_latency_ms + d
              latency_samples = latency_samples + 1L
              if d > max_latency_ms {
                max_latency_ms = d
              }
            }
          _ => ()
        }
      }
    }
  }

  let avg = if latency_samples > 0L {
    total_latency_ms / latency_samples
  } else {
    0L
  }
  {
    trajectory_count: trajectories.length(),
    total_turns,
    effective_user_turns,
    success_calls,
    partial_calls,
    failed_calls,
    unique_domains: domains.length(),
    avg_call_latency_ms: avg,
    max_call_latency_ms: max_latency_ms,
  }
}
