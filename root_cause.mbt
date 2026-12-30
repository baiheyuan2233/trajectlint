///|
/// Root-cause localization & epistemic classification over `CausalGraph`.
/// Strictly separates:
/// - `ProvableViolation`: explicit structural/lifecycle/citation/privacy breach
/// - `CandidateRootCause`: upstream failed/retried/delayed call linked explicitly
/// - `InsufficientEvidence`: missing timestamps, missing citations, or duplicates
/// Temporal correlation (`Inferred` edges) is NEVER reported as causation.

///|
#derive(Eq, Debug, ToJson)
pub(all) enum EpistemicClass {
  ProvableViolation
  CandidateRootCause
  InsufficientEvidence
}

///|
#derive(Eq, Debug, ToJson)
pub struct RootCauseGroup {
  group_id : Int32
  row : Int32
  trajectory_ref : String
  epistemic : EpistemicClass
  primary_rule : String
  first_violating_node : Int32
  upstream_root_node : Int32
  affected_answer_nodes : Array[Int32]
  evidence_path_nodes : Array[Int32]
  evidence_path_edges : Array[CausalEdgeKind]
  grouped_alert_count : Int32
  summary_code : String
  missing_info_reasons : Array[String]
}

///|
#derive(Eq, Debug, ToJson)
pub struct TrajectoryCausalReport {
  row : Int32
  trajectory_ref : String
  node_count : Int32
  edge_count : Int32
  explicit_edge_count : Int32
  inferred_edge_count : Int32
  is_dag : Bool
  cycle_count : Int32
  critical_path_nodes : Array[Int32]
  critical_path_ms : Int64
  nodes : Array[CausalNode]
  edges : Array[CausalEdge]
  root_causes : Array[RootCauseGroup]
  truncated_graph : Bool
}

///|
#derive(Eq, Debug, ToJson)
pub struct CausalDiagnosisReport {
  total_rows : Int32
  verdict : String
  total_provable_violations : Int32
  total_candidate_root_causes : Int32
  total_insufficient_evidence : Int32
  trajectories : Array[TrajectoryCausalReport]
}

///|
fn find_upstream_retry_root(
  g : CausalGraph,
  start_call_id : String,
) -> (String, Int32) {
  let visited : Map[String, Bool] = Map([])
  let mut cur = start_call_id
  let mut last_valid = start_call_id
  while cur != "" && !visited.contains(cur) {
    visited.set(cur, true)
    last_valid = cur
    match g.call_retry_of_map.get(cur) {
      Some(prev) =>
        if prev != "" && g.call_start_nodes.contains(prev) {
          cur = prev
        } else {
          break
        }
      None => break
    }
  }
  let root_node = match g.call_start_nodes.get(last_valid) {
    Some(arr) if !arr.is_empty() => arr[0]
    _ => -1
  }
  (last_valid, root_node)
}

///|
fn add_unique_int(arr : Array[Int32], v : Int32) -> Unit {
  if v < 0 {
    return
  }
  for x in arr {
    if x == v {
      return
    }
  }
  arr.push(v)
}

///|
fn add_unique_str(arr : Array[String], s : String) -> Unit {
  for x in arr {
    if x == s {
      return
    }
  }
  arr.push(s)
}

///|
fn summarize_epistemic(
  rule_id : String,
  has_upstream_retry : Bool,
) -> (EpistemicClass, String) {
  if rule_id == "R08-UNVERIFIABLE-EVIDENCE" ||
    rule_id == "R08-MISSING-CITATIONS" ||
    rule_id == "R08-DUPLICATE-CALL-ID" {
    (InsufficientEvidence, "missing_or_ambiguous_evidence")
  } else if rule_id == "R08-FUTURE-EVIDENCE" {
    if has_upstream_retry {
      (ProvableViolation, "future_evidence_after_upstream_retry")
    } else {
      (ProvableViolation, "future_evidence_late_delivery")
    }
  } else if rule_id == "R08-ORPHAN-ANSWER-REF" {
    (ProvableViolation, "orphan_citation_target")
  } else if rule_id == "R08-RETRY-CYCLE" {
    (ProvableViolation, "explicit_retry_cycle")
  } else if rule_id == "R08-INVALID-ASYNC-LIFECYCLE" {
    (ProvableViolation, "invalid_async_lifecycle")
  } else if rule_id == "R08-UNRECOVERED-FAILED-EVIDENCE" {
    (ProvableViolation, "unrecovered_failed_evidence")
  } else if rule_id.has_prefix("R06-") || rule_id.has_prefix("R07-") {
    (ProvableViolation, "privacy_or_redaction_risk")
  } else {
    (ProvableViolation, "trajectory_integrity_violation")
  }
}

///|
fn find_answer_node_for_turn(g : CausalGraph, turn_pos : Int32) -> Int32 {
  for pair in g.turn_answer_nodes {
    if pair.0 == turn_pos {
      return pair.1
    }
  }
  -1
}

///|
fn find_citation_node_for_pos(
  g : CausalGraph,
  turn_pos : Int32,
  cit_pos : Int32,
) -> Int32 {
  for item in g.citation_nodes {
    if item.1 == turn_pos && item.2 == cit_pos {
      return item.0
    }
  }
  -1
}

///|
fn unverifiable_reason_code(r : UnverifiableReason) -> String {
  match r {
    MissingAnswerCitations => "missing_answer_citations"
    MissingAnswerTimestamp => "missing_answer_timestamp"
    MissingCallTimestamp => "missing_call_timestamp"
    MissingDeliveryTimestamp => "missing_delivery_timestamp"
    AmbiguousRetryTarget => "ambiguous_retry_target"
    AmbiguousDuplicateCallId => "ambiguous_duplicate_call_id"
    UnscopedLegacyRef => "unscoped_legacy_ref"
  }
}

///|
/// Build a complete, non-echoing `TrajectoryCausalReport` for one parsed row.
pub fn diagnose_single_trajectory(
  row : Int32,
  pt : ProvenanceTrajectory,
  max_export_nodes~ : Int32 = 500,
  max_export_edges~ : Int32 = 1000,
) -> (TrajectoryCausalReport, Verdict) {
  let g = build_causal_graph(row, pt)
  let (_, is_dag) = topological_sort(g)
  let sccs = tarjan_scc(g)
  let cycles = cycle_sccs(sccs, g)
  let (cp_nodes, cp_ms, _) = critical_path(g)

  let mut explicit_cnt = 0
  let mut inferred_cnt = 0
  for e in g.edges {
    match e.epistemic {
      Explicit => explicit_cnt = explicit_cnt + 1
      Inferred => inferred_cnt = inferred_cnt + 1
    }
  }

  let audit = audit_provenance_trajectories(
    [pt],
    config=ProvenanceConfig::strict(),
  )

  // Group alerts by `(upstream_root_node, primary_rule, epistemic)` to collapse
  // multiple downstream citations/alerts sharing one upstream failure/retry root.
  let groups : Array[RootCauseGroup] = []
  let group_idx_map : Map[String, Int32] = Map([])
  let mut next_gid = 1

  let upsert = fn(
    epistemic : EpistemicClass,
    primary_rule : String,
    violating_node : Int32,
    upstream_node : Int32,
    answer_node : Int32,
    summary_code : String,
    missing_reason : String,
  ) {
    let ep_tag = match epistemic {
      ProvableViolation => "P"
      CandidateRootCause => "C"
      InsufficientEvidence => "I"
    }
    let key = ep_tag +
      ":" +
      primary_rule +
      ":" +
      upstream_node.to_string() +
      ":" +
      (if upstream_node >= 0 { "shared" } else { violating_node.to_string() })
    match group_idx_map.get(key) {
      Some(idx) => {
        let cur = groups[idx]
        add_unique_int(cur.affected_answer_nodes, answer_node)
        if missing_reason != "" {
          add_unique_str(cur.missing_info_reasons, missing_reason)
        }
        groups[idx] = {
          ..cur,
          grouped_alert_count: cur.grouped_alert_count + 1,
        }
      }
      None => {
        let pref_roots : Array[Int32] = []
        if upstream_node >= 0 {
          pref_roots.push(upstream_node)
        }
        let target_node = if violating_node >= 0 {
          violating_node
        } else {
          answer_node
        }
        let (path_nodes, path_edges) = if target_node >= 0 {
          trace_explicit_path_to_root(g, target_node, pref_roots)
        } else {
          ([], [])
        }
        let affected : Array[Int32] = []
        add_unique_int(affected, answer_node)
        let missing : Array[String] = []
        if missing_reason != "" {
          missing.push(missing_reason)
        }
        let gid = next_gid
        next_gid = next_gid + 1
        group_idx_map.set(key, groups.length())
        groups.push({
          group_id: gid,
          row,
          trajectory_ref: g.trajectory_ref,
          epistemic,
          primary_rule,
          first_violating_node: violating_node,
          upstream_root_node: upstream_node,
          affected_answer_nodes: affected,
          evidence_path_nodes: path_nodes,
          evidence_path_edges: path_edges,
          grouped_alert_count: 1,
          summary_code,
          missing_info_reasons: missing,
        })
      }
    }
  }

  let candidate_roots_seen : Map[Int32, Bool] = Map([])
  // Keep track of citation-level findings so we don't double-count generic R08 findings
  let covered_rules : Map[String, Bool] = Map([])

  // 1. Process exact citation_results (`cr.call_pos` is 1-based index into citation.call_ids!)
  for cr in audit.citation_results {
    let ans_node = find_answer_node_for_turn(g, cr.turn_pos)
    let cit_node = find_citation_node_for_pos(g, cr.turn_pos, cr.citation_pos)
    let mut cited_call_id = ""
    let mut delivery_node = -1
    if cit_node >= 0 {
      for item in g.citation_nodes {
        if item.0 == cit_node {
          let cids = item.3
          if cr.call_pos >= 1 && cr.call_pos <= cids.length() {
            cited_call_id = cids[cr.call_pos - 1]
          } else if !cids.is_empty() {
            cited_call_id = cids[0]
          }
          if cited_call_id != "" {
            match g.call_delivery_nodes.get(cited_call_id) {
              Some(arr) if !arr.is_empty() => delivery_node = arr[0]
              _ => ()
            }
          }
          break
        }
      }
    }
    match cr.status {
      Verified => ()
      Unverifiable(reason) => {
        let rcode = unverifiable_reason_code(reason)
        let rule_id = "R08-UNVERIFIABLE-EVIDENCE"
        covered_rules.set(rule_id, true)
        let v_node = if cit_node >= 0 { cit_node } else { ans_node }
        let up_node = if delivery_node >= 0 { delivery_node } else { v_node }
        upsert(
          InsufficientEvidence,
          rule_id,
          v_node,
          up_node,
          ans_node,
          rcode,
          rcode,
        )
      }
      Failed(rule_id) => {
        covered_rules.set(rule_id, true)
        let (root_id, root_node) = if cited_call_id != "" {
          find_upstream_retry_root(g, cited_call_id)
        } else {
          ("", -1)
        }
        let has_retry_root = root_id != "" && root_id != cited_call_id
        let (ep, sum_code) = summarize_epistemic(rule_id, has_retry_root)
        let v_node = if delivery_node >= 0 {
          delivery_node
        } else if cit_node >= 0 {
          cit_node
        } else {
          ans_node
        }
        let up_node = if root_node >= 0 { root_node } else { v_node }
        upsert(ep, rule_id, v_node, up_node, ans_node, sum_code, "")
        // If there is an explicit upstream failed/retried call, also emit a
        // separate `CandidateRootCause` entry so operators clearly distinguish
        // the provable downstream violation from the upstream triggering event.
        if has_retry_root &&
          root_node >= 0 &&
          !candidate_roots_seen.contains(root_node) {
          candidate_roots_seen.set(root_node, true)
          let root_failed = match g.call_status_map.get(root_id) {
            Some(Failed) | Some(Partial) => true
            _ => false
          }
          let cand_code = if root_failed {
            "upstream_call_failed_then_retried"
          } else {
            "upstream_call_retried"
          }
          upsert(
            CandidateRootCause,
            rule_id,
            v_node,
            root_node,
            ans_node,
            cand_code,
            "causal_trigger_inferred_from_retry_chain",
          )
        }
      }
    }
  }

  // 2. Process explicit graph cycles from iterative Tarjan SCC
  for comp in cycles {
    let entry_node = comp[0]
    covered_rules.set("R08-RETRY-CYCLE", true)
    upsert(
      ProvableViolation,
      "R08-RETRY-CYCLE",
      entry_node,
      entry_node,
      -1,
      "explicit_retry_cycle",
      "",
    )
  }

  // 3. Process remaining non-citation findings (privacy R06, schema R01/R02, R05, etc.)
  for f in audit.findings {
    if covered_rules.contains(f.rule_id) {
      continue
    }
    if f.severity is P2Info && f.rule_id != "R08-UNVERIFIABLE-EVIDENCE" {
      continue
    }
    let (ep, sum_code) = summarize_epistemic(f.rule_id, false)
    let miss = if ep is InsufficientEvidence { sum_code } else { "" }
    let first_ans = if !g.turn_answer_nodes.is_empty() {
      g.turn_answer_nodes[0].1
    } else {
      -1
    }
    upsert(ep, f.rule_id, first_ans, -1, first_ans, sum_code, miss)
  }

  // Sort groups deterministically by epistemic priority, then group_id
  let truncated = g.nodes.length() > max_export_nodes ||
    g.edges.length() > max_export_edges
  let out_nodes = if g.nodes.length() > max_export_nodes {
    let arr : Array[CausalNode] = []
    for i = 0; i < max_export_nodes; i = i + 1 {
      arr.push(g.nodes[i])
    }
    arr
  } else {
    g.nodes
  }
  let out_edges = if g.edges.length() > max_export_edges {
    let arr : Array[CausalEdge] = []
    for i = 0; i < max_export_edges; i = i + 1 {
      arr.push(g.edges[i])
    }
    arr
  } else {
    g.edges
  }

  (
    {
      row,
      trajectory_ref: g.trajectory_ref,
      node_count: g.nodes.length(),
      edge_count: g.edges.length(),
      explicit_edge_count: explicit_cnt,
      inferred_edge_count: inferred_cnt,
      is_dag,
      cycle_count: cycles.length(),
      critical_path_nodes: cp_nodes,
      critical_path_ms: cp_ms,
      nodes: out_nodes,
      edges: out_edges,
      root_causes: groups,
      truncated_graph: truncated,
    },
    audit.verdict,
  )
}

///|
/// Diagnose causal integrity and localize root causes across a strict publishable
/// JSONL input. Enforces strict schema & clean identifiers; never echoes raw PII.
pub fn diagnose_causal_jsonl(
  input : String,
) -> Result[CausalDiagnosisReport, String] {
  let items : Array[ProvenanceTrajectory] = []
  let cache : Map[String, Bool] = Map([])
  for line in strip_bom(input).split("\n") {
    let raw = line.trim().to_owned()
    if raw == "" {
      continue
    }
    match parse_publishable_trajectory_json(raw, clean_id_cache=cache) {
      Ok(pt) => items.push(pt)
      Err(e) => return Err(e)
    }
  }
  if items.is_empty() {
    return Err("empty input")
  }
  let reports : Array[TrajectoryCausalReport] = []
  let mut overall_hold = false
  let mut total_prov = 0
  let mut total_cand = 0
  let mut total_insuff = 0
  for i = 0; i < items.length(); i = i + 1 {
    let (rep, v) = diagnose_single_trajectory(i + 1, items[i])
    if v is Hold {
      overall_hold = true
    }
    for rc in rep.root_causes {
      match rc.epistemic {
        ProvableViolation => total_prov = total_prov + 1
        CandidateRootCause => total_cand = total_cand + 1
        InsufficientEvidence => total_insuff = total_insuff + 1
      }
    }
    reports.push(rep)
  }
  // Also run cross-row strict provenance audit so cross-row duplicate call IDs trigger HOLD
  let cross_audit = audit_provenance_trajectories(
    items,
    config=ProvenanceConfig::strict(),
  )
  if cross_audit.verdict is Hold {
    overall_hold = true
    if total_prov == 0 && total_insuff == 0 {
      total_insuff = 1
    }
  }
  Ok({
    total_rows: items.length(),
    verdict: if overall_hold {
      "HOLD"
    } else {
      "GO"
    },
    total_provable_violations: total_prov,
    total_candidate_root_causes: total_cand,
    total_insufficient_evidence: total_insuff,
    trajectories: reports,
  })
}
