///|
/// Pure MoonBit causal dependency graph representation for agent trajectories.
/// Every node and edge uses anonymous 1-based coordinates and opaque
/// `traj#<hex>` hashes — zero raw PII, IDs, URLs, or message content escape.

///|
#derive(Eq, Debug, ToJson)
pub(all) enum CausalNodeKind {
  UserTurn
  AssistantAnswer
  ToolCallStart
  ToolCallFinish
  ToolDelivery
  CitationRef
  RetryAttempt
}

///|
#derive(Eq, Debug, ToJson)
pub(all) enum CausalEdgeKind {
  TurnOrder
  CallLifecycle
  RetryChain
  AnswerCites
  ParallelGroupMember
  ParentChild
  TemporalPrecedence
}

///|
/// Epistemic status of a directed edge. Temporal ordering without explicit
/// structural linkage is strictly `Inferred` and never promoted to causation.
#derive(Eq, Debug, ToJson)
pub(all) enum EdgeEpistemic {
  Explicit
  Inferred
}

///|
#derive(Eq, Debug, ToJson)
pub struct CausalNode {
  id : Int32
  row : Int32
  turn_pos : Int32
  call_pos : Int32
  citation_pos : Int32
  kind : CausalNodeKind
  has_timestamp : Bool
  timestamp_ms : Int64
  status_tag : String
}

///|
#derive(Eq, Debug, ToJson)
pub struct CausalEdge {
  from : Int32
  to : Int32
  kind : CausalEdgeKind
  epistemic : EdgeEpistemic
  weight_ms : Int64
}

///|
/// Directed event graph stored with forward and reverse edge-index adjacency
/// lists for linear `O(V + E)` traversal.
pub struct CausalGraph {
  row : Int32
  trajectory_ref : String
  nodes : Array[CausalNode]
  edges : Array[CausalEdge]
  adj : Array[Array[Int32]]
  rev_adj : Array[Array[Int32]]
  // Internal lookup maps kept out of serialized JSON reports (no raw IDs escape).
  call_start_nodes : Map[String, Array[Int32]]
  call_finish_nodes : Map[String, Array[Int32]]
  call_delivery_nodes : Map[String, Array[Int32]]
  call_turn_pos : Map[String, Int32]
  call_pos_map : Map[String, Int32]
  call_status_map : Map[String, CallStatus]
  call_retry_of_map : Map[String, String]
  citation_nodes : Array[(Int32, Int32, Int32, Array[String], ClaimRole)]
  turn_answer_nodes : Array[(Int32, Int32)]
  // Per-call retry attempt node ID when `retry_of != ""`
  call_retry_node : Map[String, Int32]
  // Track raw call metadata indexed by start node ID for internal root-cause tracing
  node_call_id : Map[Int32, String]
}

///|
fn causal_add_node(
  g : CausalGraph,
  turn_pos : Int32,
  call_pos : Int32,
  citation_pos : Int32,
  kind : CausalNodeKind,
  instant : AuditInstant?,
  status_tag : String,
) -> Int32 {
  let id = g.nodes.length()
  let (has_ts, ts_ms) = match instant {
    Some(t) => (true, t.ms)
    None => (false, 0L)
  }
  g.nodes.push({
    id,
    row: g.row,
    turn_pos,
    call_pos,
    citation_pos,
    kind,
    has_timestamp: has_ts,
    timestamp_ms: ts_ms,
    status_tag,
  })
  g.adj.push([])
  g.rev_adj.push([])
  id
}

///|
fn causal_add_edge(
  g : CausalGraph,
  from : Int32,
  to : Int32,
  kind : CausalEdgeKind,
  epistemic : EdgeEpistemic,
  weight_ms : Int64,
) -> Unit {
  if from < 0 || to < 0 || from >= g.nodes.length() || to >= g.nodes.length() {
    return
  }
  let idx = g.edges.length()
  g.edges.push({ from, to, kind, epistemic, weight_ms, })
  g.adj[from].push(idx)
  g.rev_adj[to].push(idx)
}

///|
fn push_node_id(
  m : Map[String, Array[Int32]],
  key : String,
  id : Int32,
) -> Unit {
  match m.get(key) {
    Some(arr) => arr.push(id)
    None => m.set(key, [id])
  }
}

///|
fn parse_opt_instant(s : String) -> AuditInstant? {
  if s == "" {
    return None
  }
  match parse_audit_instant(s) {
    Ok(t) => Some(t)
    Err(_) => None
  }
}

///|
fn nonneg_delta_ms(later : AuditInstant?, earlier : AuditInstant?) -> Int64 {
  match (later, earlier) {
    (Some(b), Some(a)) => {
      let d = b.ceil_delta(a)
      if d > 0L {
        d
      } else {
        0L
      }
    }
    _ => 0L
  }
}

///|
fn call_status_tag(st : CallStatus) -> String {
  match st {
    Success => "success"
    Partial => "partial"
    Failed => "failed"
  }
}

///|
fn claim_role_tag(role : ClaimRole) -> String {
  match role {
    Supporting => "supporting"
    NegativeEvidence => "negative_evidence"
  }
}

///|
/// Build a causal dependency graph with optional explicit `parent_call_id` links
/// (`(child_call_id, parent_call_id)`). Never conflates parent-child ordering
/// with `parallel_group` permission.
pub fn build_causal_graph_with_parents(
  row : Int32,
  pt : ProvenanceTrajectory,
  parent_links : Array[(String, String)],
) -> (CausalGraph, Array[String]) {
  let g = build_causal_graph(row, pt)
  let missing_parents : Array[String] = []
  for pair in parent_links {
    let (child_id, parent_id) = pair
    if child_id == "" || parent_id == "" {
      continue
    }
    let child_nodes = g.call_start_nodes.get(child_id)
    let parent_nodes = g.call_start_nodes.get(parent_id)
    match (parent_nodes, child_nodes) {
      (Some(pns), Some(cns)) =>
        for pn in pns {
          for cn in cns {
            causal_add_edge(g, pn, cn, ParentChild, Explicit, 0L)
          }
        }
      (None, Some(_)) => missing_parents.push(parent_id)
      _ => ()
    }
  }
  (g, missing_parents)
}

///|
/// Build a causal dependency graph for one parsed `ProvenanceTrajectory`.
/// Runs in `O(V + E)` time (plus `O(V log V)` sort solely to emit linear
/// adjacent-in-time `Inferred` temporal links without quadratic blowup).
pub fn build_causal_graph(
  row : Int32,
  pt : ProvenanceTrajectory,
) -> CausalGraph {
  let traj_ref = "traj#" + content_fingerprint(pt.trajectory.id)
  let g : CausalGraph = {
    row,
    trajectory_ref: traj_ref,
    nodes: [],
    edges: [],
    adj: [],
    rev_adj: [],
    call_start_nodes: Map([]),
    call_finish_nodes: Map([]),
    call_delivery_nodes: Map([]),
    call_turn_pos: Map([]),
    call_pos_map: Map([]),
    call_status_map: Map([]),
    call_retry_of_map: Map([]),
    citation_nodes: [],
    turn_answer_nodes: [],
    call_retry_node: Map([]),
    node_call_id: Map([]),
  }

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

  let turns = pt.trajectory.turns
  let turn_primary_node : Array[Int32] = []
  let group_anchor_node : Map[String, Int32] = Map([])
  let retry_links : Array[(Int32, String)] = []

  // Pass 1: emit nodes, turn order, call lifecycle, parallel groups, citations
  for k = 0; k < turns.length(); k = k + 1 {
    let t = turns[k]
    let turn_pos = k + 1
    let t_inst = parse_opt_instant(t.timestamp)
    let is_assistant = t.role == "assistant"
    let t_kind = if is_assistant { AssistantAnswer } else { UserTurn }
    let t_status = if is_assistant { "assistant" } else { t.role }
    let t_node = causal_add_node(g, turn_pos, 0, 0, t_kind, t_inst, t_status)
    turn_primary_node.push(t_node)
    let trigger_node = if is_assistant && k > 0 {
      turn_primary_node[k - 1]
    } else {
      t_node
    }
    if k > 0 {
      let prev_node = turn_primary_node[k - 1]
      let prev_inst = parse_opt_instant(turns[k - 1].timestamp)
      let w = nonneg_delta_ms(t_inst, prev_inst)
      causal_add_edge(g, prev_node, t_node, TurnOrder, Explicit, w)
    }
    if is_assistant {
      g.turn_answer_nodes.push((turn_pos, t_node))
    }

    for j = 0; j < t.tool_calls.length(); j = j + 1 {
      let tc = t.tool_calls[j]
      let call_pos = j + 1
      let s_inst = parse_opt_instant(tc.started_at)
      let f_inst = parse_opt_instant(tc.finished_at)
      let meta = call_meta_map.get(tc.call_id)
      let st_tag = call_status_tag(tc.status)

      let start_node = causal_add_node(
        g,
        turn_pos,
        call_pos,
        0,
        ToolCallStart,
        s_inst,
        st_tag,
      )
      let finish_node = causal_add_node(
        g,
        turn_pos,
        call_pos,
        0,
        ToolCallFinish,
        f_inst,
        st_tag,
      )
      let exec_dur = nonneg_delta_ms(f_inst, s_inst)
      causal_add_edge(
        g,
        start_node,
        finish_node,
        CallLifecycle,
        Explicit,
        exec_dur,
      )

      let mut delivery_node = finish_node
      match meta {
        Some(m) => {
          if m.parallel_group != "" {
            match group_anchor_node.get(m.parallel_group) {
              Some(anchor) =>
                causal_add_edge(
                  g,
                  anchor,
                  start_node,
                  ParallelGroupMember,
                  Explicit,
                  0L,
                )
              None => {
                group_anchor_node.set(m.parallel_group, trigger_node)
                causal_add_edge(
                  g,
                  trigger_node,
                  start_node,
                  ParallelGroupMember,
                  Explicit,
                  0L,
                )
              }
            }
          } else {
            causal_add_edge(
              g,
              trigger_node,
              start_node,
              CallLifecycle,
              Explicit,
              0L,
            )
          }
          if m.delivered_at != "" {
            let d_inst = parse_opt_instant(m.delivered_at)
            let d_tag = match m.execution_mode {
              Async => "async_delivered"
              Sync => "sync_delivered"
              Unspecified => "delivered"
            }
            let dn = causal_add_node(
              g,
              turn_pos,
              call_pos,
              0,
              ToolDelivery,
              d_inst,
              d_tag,
            )
            let wait_dur = nonneg_delta_ms(d_inst, f_inst)
            causal_add_edge(
              g,
              finish_node,
              dn,
              CallLifecycle,
              Explicit,
              wait_dur,
            )
            delivery_node = dn
          } else if m.execution_mode is Async {
            let dn = causal_add_node(
              g,
              turn_pos,
              call_pos,
              0,
              ToolDelivery,
              None,
              "async_undelivered",
            )
            causal_add_edge(g, finish_node, dn, CallLifecycle, Explicit, 0L)
            delivery_node = dn
          }
          if m.retry_of != "" {
            let rn = causal_add_node(
              g,
              turn_pos,
              call_pos,
              0,
              RetryAttempt,
              s_inst,
              st_tag,
            )
            causal_add_edge(g, rn, start_node, RetryChain, Explicit, 0L)
            retry_links.push((rn, m.retry_of))
            if tc.call_id != "" {
              g.call_retry_node.set(tc.call_id, rn)
              g.call_retry_of_map.set(tc.call_id, m.retry_of)
            }
          }
        }
        None =>
          causal_add_edge(
            g,
            trigger_node,
            start_node,
            CallLifecycle,
            Explicit,
            0L,
          )
      }

      if tc.call_id != "" {
        push_node_id(g.call_start_nodes, tc.call_id, start_node)
        push_node_id(g.call_finish_nodes, tc.call_id, finish_node)
        push_node_id(g.call_delivery_nodes, tc.call_id, delivery_node)
        g.call_turn_pos.set(tc.call_id, turn_pos)
        g.call_pos_map.set(tc.call_id, call_pos)
        g.call_status_map.set(tc.call_id, tc.status)
        g.node_call_id.set(start_node, tc.call_id)
        g.node_call_id.set(finish_node, tc.call_id)
        g.node_call_id.set(delivery_node, tc.call_id)
      }
    }

    if is_assistant {
      let cits = match turn_cits_map.get(t.turn_index) {
        Some(cs) => cs
        None => []
      }
      for ci = 0; ci < cits.length(); ci = ci + 1 {
        let cit = cits[ci]
        let c_pos = ci + 1
        let cn = causal_add_node(
          g,
          turn_pos,
          0,
          c_pos,
          CitationRef,
          t_inst,
          claim_role_tag(cit.role),
        )
        causal_add_edge(g, cn, t_node, AnswerCites, Explicit, 0L)
        g.citation_nodes.push((cn, turn_pos, c_pos, cit.call_ids, cit.role))
        for cid in cit.call_ids {
          match g.call_delivery_nodes.get(cid) {
            Some(dnodes) =>
              for dn in dnodes {
                let d_node = g.nodes[dn]
                let w = match (t_inst, d_node.has_timestamp) {
                  (Some(ti), true) =>
                    if ti.ms > d_node.timestamp_ms {
                      ti.ms - d_node.timestamp_ms
                    } else {
                      0L
                    }
                  _ => 0L
                }
                causal_add_edge(g, dn, cn, AnswerCites, Explicit, w)
              }
            None => ()
          }
        }
      }
    }
  }

  // Pass 2: connect explicit retry chains (handles forward refs & cycles)
  for pair in retry_links {
    let (rn, target_id) = pair
    match g.call_finish_nodes.get(target_id) {
      Some(fnodes) =>
        for fn_id in fnodes {
          causal_add_edge(g, fn_id, rn, RetryChain, Explicit, 0L)
        }
      None => ()
    }
  }

  // Pass 3: add strictly linear `Inferred` temporal precedence edges between
  // timestamped tool finish/delivery events and adjacent assistant answers when
  // no explicit edge already links them. Never promoted to provable causation.
  let timed_events : Array[(Int64, Int32)] = []
  for node in g.nodes {
    if node.has_timestamp {
      match node.kind {
        ToolCallFinish | ToolDelivery | AssistantAnswer =>
          timed_events.push((node.timestamp_ms, node.id))
        _ => ()
      }
    }
  }
  timed_events.sort_by(fn(a, b) {
    if a.0 == b.0 {
      a.1.compare(b.1)
    } else {
      a.0.compare(b.0)
    }
  })
  for i = 0; i + 1 < timed_events.length(); i = i + 1 {
    let (t1, u) = timed_events[i]
    let (t2, v) = timed_events[i + 1]
    if u == v || g.nodes[u].turn_pos == g.nodes[v].turn_pos {
      continue
    }
    let mut has_explicit = false
    for e_idx in g.adj[u] {
      let e = g.edges[e_idx]
      if e.to == v && e.epistemic is Explicit {
        has_explicit = true
        break
      }
    }
    if !has_explicit {
      let w = if t2 > t1 { t2 - t1 } else { 0L }
      causal_add_edge(g, u, v, TemporalPrecedence, Inferred, w)
    }
  }

  g
}
