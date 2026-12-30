///|
/// Linear `O(V + E)` iterative graph analysis algorithms over `CausalGraph`.
/// All algorithms operate on `Explicit` edges by default so temporal correlation
/// (`Inferred` edges) can never create false cycles or false critical paths.

///|
/// Kahn's topological sort over explicit edges.
/// Returns `(order, is_dag)`. If `is_dag` is false, `order` contains the
/// acyclic prefix only and at least one explicit cycle exists.
pub fn topological_sort(g : CausalGraph) -> (Array[Int32], Bool) {
  let n = g.nodes.length()
  let indeg : Array[Int32] = Array::make(n, 0)
  for e in g.edges {
    if e.epistemic is Explicit {
      indeg[e.to] = indeg[e.to] + 1
    }
  }
  let queue : Array[Int32] = []
  for i = 0; i < n; i = i + 1 {
    if indeg[i] == 0 {
      queue.push(i)
    }
  }
  let order : Array[Int32] = []
  let mut head = 0
  while head < queue.length() {
    let u = queue[head]
    head = head + 1
    order.push(u)
    for e_idx in g.adj[u] {
      let e = g.edges[e_idx]
      if e.epistemic is Explicit {
        let v = e.to
        indeg[v] = indeg[v] - 1
        if indeg[v] == 0 {
          queue.push(v)
        }
      }
    }
  }
  (order, order.length() == n)
}

///|
/// Iterative Tarjan's strongly connected components over explicit edges.
/// Non-recursive so deep chains (10k–50k nodes) never overflow the call stack.
/// Complexity: `O(V + E)`.
pub fn tarjan_scc(g : CausalGraph) -> Array[Array[Int32]] {
  let n = g.nodes.length()
  let index : Array[Int32] = Array::make(n, -1)
  let lowlink : Array[Int32] = Array::make(n, 0)
  let on_stack : Array[Bool] = Array::make(n, false)
  let tarjan_stack : Array[Int32] = []
  let sccs : Array[Array[Int32]] = []
  let mut next_idx = 0

  // Call-stack simulation: (node, next_adj_offset)
  let call_node : Array[Int32] = []
  let call_pos : Array[Int32] = []

  for start = 0; start < n; start = start + 1 {
    if index[start] != -1 {
      continue
    }
    index[start] = next_idx
    lowlink[start] = next_idx
    next_idx = next_idx + 1
    tarjan_stack.push(start)
    on_stack[start] = true
    call_node.push(start)
    call_pos.push(0)

    while !call_node.is_empty() {
      let top = call_node.length() - 1
      let u = call_node[top]
      let p = call_pos[top]
      let edges = g.adj[u]
      if p < edges.length() {
        call_pos[top] = p + 1
        let e = g.edges[edges[p]]
        if !(e.epistemic is Explicit) {
          continue
        }
        let v = e.to
        if index[v] == -1 {
          index[v] = next_idx
          lowlink[v] = next_idx
          next_idx = next_idx + 1
          tarjan_stack.push(v)
          on_stack[v] = true
          call_node.push(v)
          call_pos.push(0)
        } else if on_stack[v] {
          if index[v] < lowlink[u] {
            lowlink[u] = index[v]
          }
        }
      } else {
        let _ = call_node.pop()
        let _ = call_pos.pop()
        if lowlink[u] == index[u] {
          let comp : Array[Int32] = []
          while true {
            let w = match tarjan_stack.pop() {
              Some(val) => val
              None => break
            }
            on_stack[w] = false
            comp.push(w)
            if w == u {
              break
            }
          }
          sccs.push(comp)
        }
        if !call_node.is_empty() {
          let parent = call_node[call_node.length() - 1]
          if lowlink[u] < lowlink[parent] {
            lowlink[parent] = lowlink[u]
          }
        }
      }
    }
  }
  sccs
}

///|
/// Return only SCCs that represent true cycles (size > 1 or explicit self-loop).
pub fn cycle_sccs(
  sccs : Array[Array[Int32]],
  g : CausalGraph,
) -> Array[Array[Int32]] {
  let out : Array[Array[Int32]] = []
  for comp in sccs {
    if comp.length() > 1 {
      out.push(comp)
    } else if comp.length() == 1 {
      let u = comp[0]
      for e_idx in g.adj[u] {
        let e = g.edges[e_idx]
        if e.epistemic is Explicit && e.to == u {
          out.push(comp)
          break
        }
      }
    }
  }
  out
}

///|
/// Reverse BFS returning all node IDs that can reach any node in `targets`.
/// When `explicit_only` is true, `Inferred` temporal edges are ignored.
/// Complexity: `O(V + E)`.
pub fn backward_reachable(
  g : CausalGraph,
  targets : Array[Int32],
  explicit_only : Bool,
) -> Array[Int32] {
  let n = g.nodes.length()
  let visited : Array[Bool] = Array::make(n, false)
  let queue : Array[Int32] = []
  for t in targets {
    if t >= 0 && t < n && !visited[t] {
      visited[t] = true
      queue.push(t)
    }
  }
  let mut head = 0
  while head < queue.length() {
    let v = queue[head]
    head = head + 1
    for e_idx in g.rev_adj[v] {
      let e = g.edges[e_idx]
      if explicit_only && !(e.epistemic is Explicit) {
        continue
      }
      let u = e.from
      if !visited[u] {
        visited[u] = true
        queue.push(u)
      }
    }
  }
  queue
}

///|
/// DAG critical path (longest non-negative-weight explicit path) via linear
/// topological DP. Returns `(path_nodes, total_weight_ms, has_cycle)`.
/// When explicit cycles exist, skips cyclic nodes safely and sets `has_cycle=true`.
pub fn critical_path(g : CausalGraph) -> (Array[Int32], Int64, Bool) {
  let n = g.nodes.length()
  if n == 0 {
    return ([], 0L, false)
  }
  let (order, is_dag) = topological_sort(g)
  let dist : Array[Int64] = Array::make(n, 0L)
  let prev : Array[Int32] = Array::make(n, -1)
  let mut best_node = -1
  let mut best_dist = -1L

  for u in order {
    if dist[u] > best_dist {
      best_dist = dist[u]
      best_node = u
    }
    for e_idx in g.adj[u] {
      let e = g.edges[e_idx]
      if !(e.epistemic is Explicit) {
        continue
      }
      let v = e.to
      let w = if e.weight_ms > 0L { e.weight_ms } else { 0L }
      let cand = dist[u] + w
      if cand > dist[v] {
        dist[v] = cand
        prev[v] = u
      }
    }
  }
  let rev_path : Array[Int32] = []
  let mut cur = best_node
  while cur != -1 {
    rev_path.push(cur)
    cur = prev[cur]
  }
  let path : Array[Int32] = []
  for i = rev_path.length() - 1; i >= 0; i = i - 1 {
    path.push(rev_path[i])
  }
  (path, if best_dist > 0L { best_dist } else { 0L }, !is_dag)
}

///|
/// Trace a shortest reverse explicit path from `target` back to a source
/// matching `predicate` (or farthest reachable source if none matches).
/// Returns `(path_nodes_forward, path_edge_kinds_forward)`.
pub fn trace_explicit_path_to_root(
  g : CausalGraph,
  target : Int32,
  preferred_roots : Array[Int32],
) -> (Array[Int32], Array[CausalEdgeKind]) {
  let n = g.nodes.length()
  if target < 0 || target >= n {
    return ([], [])
  }
  let is_pref : Array[Bool] = Array::make(n, false)
  for r in preferred_roots {
    if r >= 0 && r < n {
      is_pref[r] = true
    }
  }
  let visited : Array[Bool] = Array::make(n, false)
  let next_node : Array[Int32] = Array::make(n, -1)
  let next_edge : Array[CausalEdgeKind] = Array::make(n, CallLifecycle)
  let queue : Array[Int32] = [target]
  visited[target] = true
  let mut found = -1
  let mut head = 0
  while head < queue.length() {
    let v = queue[head]
    head = head + 1
    if is_pref[v] && v != target {
      found = v
      break
    }
    for e_idx in g.rev_adj[v] {
      let e = g.edges[e_idx]
      if !(e.epistemic is Explicit) {
        continue
      }
      // Prefer RetryChain and AnswerCites edges over TurnOrder for causal clarity
      if e.kind is TurnOrder || e.kind is ParallelGroupMember {
        continue
      }
      let u = e.from
      if !visited[u] {
        visited[u] = true
        next_node[u] = v
        next_edge[u] = e.kind
        queue.push(u)
      }
    }
  }
  if found == -1 {
    if is_pref[target] {
      return ([target], [])
    }
    found = queue[queue.length() - 1]
  }
  let path_nodes : Array[Int32] = []
  let path_edges : Array[CausalEdgeKind] = []
  let mut cur = found
  let mut guard_steps = 0
  while cur != -1 && guard_steps <= n {
    path_nodes.push(cur)
    if cur == target {
      break
    }
    path_edges.push(next_edge[cur])
    cur = next_node[cur]
    guard_steps = guard_steps + 1
  }
  (path_nodes, path_edges)
}
