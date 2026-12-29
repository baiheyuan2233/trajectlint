///|
/// Pure MoonBit incremental / streaming session for Answer-level Evidence Provenance auditing.
/// Processes one JSONL trajectory at a time, immediately dropping its parsed AST and body strings
/// while maintaining exact cross-trajectory invariants:
/// - Global unique `call_id` detection (`R02-DUP-CALL-ID`)
/// - Retroactive revocation of earlier `Verified` citations when a later trajectory reuses a `call_id`
/// - Exact P0/P1/P2 counts, score, verdict, and `AnswerProvenanceSummary`
/// - Exact 1-based global line numbers on parse errors
/// - Bounded `findings` buffer (never silently drops P0/P1/P2 counts or verdict!)

///|
pub struct ProvenanceStreamSession {
  config : ProvenanceConfig
  max_findings : Int32
  mut line_no : Int32
  mut pending_line : String
  mut bom_stripped : Bool
  mut total_trajectories : Int32
  mut total_calls : Int32
  mut unique_valid_docs : Int32
  mut valid_content_bytes : Int32
  mut p0_count : Int32
  mut p1_count : Int32
  mut p2_count : Int32
  mut total_assistant_turns : Int32
  mut turns_with_citations : Int32
  mut turns_missing_citations : Int32
  mut total_citations : Int32
  mut verified_citations : Int32
  mut unverifiable_citations : Int32
  mut failed_citations : Int32
  mut clock_skew_tolerated_count : Int32
  mut truncated_findings : Int32
  global_call_ids : Map[String, String]
  dup_call_ids : Map[String, Bool]
  first_verified_primary : Map[String, (String, String)]
  first_verified_extra : Map[String, Array[(String, String)]]
  findings : Array[Finding]
}

///|
pub fn ProvenanceStreamSession::new(
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
  max_findings~ : Int32 = 2000,
) -> ProvenanceStreamSession {
  {
    config,
    max_findings,
    line_no: 0,
    pending_line: "",
    bom_stripped: false,
    total_trajectories: 0,
    total_calls: 0,
    unique_valid_docs: 0,
    valid_content_bytes: 0,
    p0_count: 0,
    p1_count: 0,
    p2_count: 0,
    total_assistant_turns: 0,
    turns_with_citations: 0,
    turns_missing_citations: 0,
    total_citations: 0,
    verified_citations: 0,
    unverifiable_citations: 0,
    failed_citations: 0,
    clock_skew_tolerated_count: 0,
    truncated_findings: 0,
    global_call_ids: Map([]),
    dup_call_ids: Map([]),
    first_verified_primary: Map([]),
    first_verified_extra: Map([]),
    findings: [],
  }
}

///|
pub fn ProvenanceStreamSession::truncated_findings_count(
  self : ProvenanceStreamSession,
) -> Int32 {
  self.truncated_findings
}

///|
fn ProvenanceStreamSession::push_finding(
  self : ProvenanceStreamSession,
  f : Finding,
) -> Unit {
  if is_rule_ignored(self.config.base.ignored_rules, f.rule_id) {
    return
  }
  match f.severity {
    P0Critical => self.p0_count = self.p0_count + 1
    P1Warning => self.p1_count = self.p1_count + 1
    P2Info => self.p2_count = self.p2_count + 1
  }
  if self.findings.length() < self.max_findings {
    self.findings.push(f)
  } else {
    self.truncated_findings = self.truncated_findings + 1
  }
}

///|
fn ProvenanceStreamSession::process_line(
  self : ProvenanceStreamSession,
  raw_line : String,
) -> Result[Unit, String] {
  self.line_no = self.line_no + 1
  let trimmed = raw_line.trim().to_owned()
  if trimmed == "" {
    return Ok(())
  }
  let pt = match parse_provenance_trajectory_json(trimmed) {
    Ok(v) => v
    Err(e) => return Err("line " + self.line_no.to_string() + ": " + e)
  }
  let traj = pt.trajectory
  let prov = pt.provenance

  // Track which call_ids in THIS trajectory collide with earlier trajectories (minimal allocations)
  let seen_in_this_traj : Map[String, Bool] = Map([])
  let mut cross_dup_found = false

  for k = 0; k < traj.turns.length(); k = k + 1 {
    let turn = traj.turns[k]
    for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
      let cid = turn.tool_calls[ci].call_id
      let is_local_dup = seen_in_this_traj.contains(cid)
      if !is_local_dup {
        seen_in_this_traj.set(cid, true)
      }
      if self.global_call_ids.contains(cid) {
        cross_dup_found = true
        self.dup_call_ids.set(cid, true)
        if !is_local_dup {
          let cloc = "turn[" +
            (k + 1).to_string() +
            "].call[" +
            (ci + 1).to_string() +
            "].call_id"
          self.push_finding({
            rule_id: "R02-DUP-CALL-ID",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: cloc,
            message: "Duplicate call_id detected across dataset",
          })
        }
        // Retroactively revoke any Verified citations saved from the FIRST trajectory!
        match self.first_verified_primary.get(cid) {
          Some((sv_tid, sv_loc)) => {
            if self.verified_citations > 0 {
              self.verified_citations = self.verified_citations - 1
            }
            self.unverifiable_citations = self.unverifiable_citations + 1
            let sev = if self.config.strict_provenance {
              P0Critical
            } else {
              P2Info
            }
            self.push_finding({
              rule_id: "R08-UNVERIFIABLE-EVIDENCE",
              severity: sev,
              trajectory_id: sv_tid,
              location: sv_loc,
              message: "Citation references a duplicate call_id across dataset; evidence source is ambiguous" +
              (if self.config.strict_provenance {
                " (strict provenance mode: HOLD)"
              } else {
                ""
              }),
            })
            self.first_verified_primary.remove(cid)
          }
          None => ()
        }
        match self.first_verified_extra.get(cid) {
          Some(saved_list) => {
            for si = 0; si < saved_list.length(); si = si + 1 {
              let (sv_tid, sv_loc) = saved_list[si]
              if self.verified_citations > 0 {
                self.verified_citations = self.verified_citations - 1
              }
              self.unverifiable_citations = self.unverifiable_citations + 1
              let sev = if self.config.strict_provenance {
                P0Critical
              } else {
                P2Info
              }
              self.push_finding({
                rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                severity: sev,
                trajectory_id: sv_tid,
                location: sv_loc,
                message: "Citation references a duplicate call_id across dataset; evidence source is ambiguous" +
                (if self.config.strict_provenance {
                  " (strict provenance mode: HOLD)"
                } else {
                  ""
                }),
              })
            }
            self.first_verified_extra.remove(cid)
          }
          None => ()
        }
      } else {
        self.global_call_ids.set(cid, traj.id)
      }
    }
  }

  // Run single-trajectory audit via existing core logic (zero rule drift!)
  let sub = audit_provenance_trajectories([pt], config=self.config)
  self.total_trajectories = self.total_trajectories + 1
  self.total_calls = self.total_calls + sub.base.total_calls
  self.unique_valid_docs = self.unique_valid_docs + sub.base.unique_valid_docs
  self.valid_content_bytes = self.valid_content_bytes +
    sub.base.valid_content_bytes

  let s = sub.summary
  self.total_assistant_turns = self.total_assistant_turns +
    s.total_assistant_turns
  self.turns_with_citations = self.turns_with_citations + s.turns_with_citations
  self.turns_missing_citations = self.turns_missing_citations +
    s.turns_missing_citations
  self.total_citations = self.total_citations + s.total_citations
  self.clock_skew_tolerated_count = self.clock_skew_tolerated_count +
    s.clock_skew_tolerated_count

  let mut cur_verified = s.verified_citations
  let mut cur_unverif = s.unverifiable_citations
  let cur_failed = s.failed_citations

  // Reconcile citations on THIS trajectory if they reference a cross-traj duplicate call_id,
  // AND save Verified citations so a future duplicate can retroactively revoke them.
  let turn_meta_map : Map[Int32, Array[AnswerCitation]] = Map([])
  for mi = 0; mi < prov.turn_meta.length(); mi = mi + 1 {
    let tm = prov.turn_meta[mi]
    turn_meta_map.set(tm.turn_index, tm.citations)
  }
  for ri = 0; ri < sub.citation_results.length(); ri = ri + 1 {
    let cr = sub.citation_results[ri]
    if cr.status is Verified {
      let t_idx = cr.turn_pos - 1
      if t_idx >= 0 && t_idx < traj.turns.length() {
        let turn = traj.turns[t_idx]
        match turn_meta_map.get(turn.turn_index) {
          Some(cits) => {
            let c_idx = cr.citation_pos - 1
            if c_idx >= 0 && c_idx < cits.length() {
              let call_ids = cits[c_idx].call_ids
              let k_idx = cr.call_pos - 1
              if k_idx >= 0 && k_idx < call_ids.length() {
                let ref_cid = call_ids[k_idx]
                let cloc = "turn[" +
                  cr.turn_pos.to_string() +
                  "].citations[" +
                  cr.citation_pos.to_string() +
                  "].call[" +
                  cr.call_pos.to_string() +
                  "]"
                if cross_dup_found && self.dup_call_ids.contains(ref_cid) {
                  // This citation referenced a cross-traj duplicate -> revoke immediately!
                  if cur_verified > 0 {
                    cur_verified = cur_verified - 1
                  }
                  cur_unverif = cur_unverif + 1
                  let sev = if self.config.strict_provenance {
                    P0Critical
                  } else {
                    P2Info
                  }
                  self.push_finding({
                    rule_id: "R08-UNVERIFIABLE-EVIDENCE",
                    severity: sev,
                    trajectory_id: traj.id,
                    location: cloc,
                    message: "Citation references a duplicate call_id across dataset; evidence source is ambiguous" +
                    (if self.config.strict_provenance {
                      " (strict provenance mode: HOLD)"
                    } else {
                      ""
                    }),
                  })
                } else {
                  let entry : (String, String) = (traj.id, cloc)
                  if !self.first_verified_primary.contains(ref_cid) {
                    self.first_verified_primary.set(ref_cid, entry)
                  } else {
                    match self.first_verified_extra.get(ref_cid) {
                      Some(arr) => arr.push(entry)
                      None => self.first_verified_extra.set(ref_cid, [entry])
                    }
                  }
                }
              }
            }
          }
          None => ()
        }
      }
    }
  }

  self.verified_citations = self.verified_citations + cur_verified
  self.unverifiable_citations = self.unverifiable_citations + cur_unverif
  self.failed_citations = self.failed_citations + cur_failed

  for fi = 0; fi < sub.findings.length(); fi = fi + 1 {
    self.push_finding(sub.findings[fi])
  }
  Ok(())
}

///|
/// Feed an arbitrary UTF-8 JSONL chunk (may split lines across chunk boundaries).
/// Uses zero-`Array[Char]` line iteration to avoid chunk-scale heap inflation.
pub fn ProvenanceStreamSession::feed_jsonl(
  self : ProvenanceStreamSession,
  chunk : String,
) -> Result[Unit, String] {
  let mut data = chunk
  if !self.bom_stripped {
    data = strip_bom(data)
    self.bom_stripped = true
  }
  let combined = if self.pending_line == "" {
    data
  } else {
    self.pending_line + data
  }
  let mut prev = ""
  let mut has_prev = false
  for part in combined.split("\n") {
    let s = part.to_owned()
    if has_prev {
      match self.process_line(prev) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    }
    prev = s
    has_prev = true
  }
  self.pending_line = if has_prev { prev } else { "" }
  Ok(())
}

///|
/// Flush trailing line (without requiring trailing newline) and finalize aggregate report.
pub fn ProvenanceStreamSession::finish(
  self : ProvenanceStreamSession,
) -> Result[ProvenanceAuditReport, String] {
  if self.pending_line.trim().to_owned() != "" {
    let tail = self.pending_line
    self.pending_line = ""
    match self.process_line(tail) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  } else {
    self.pending_line = ""
  }

  if self.total_trajectories == 0 {
    self.push_finding({
      rule_id: "R00-EMPTY-DATASET",
      severity: P0Critical,
      trajectory_id: "dataset",
      location: "dataset",
      message: "Input dataset contains zero trajectories",
    })
  } else if self.total_assistant_turns == 0 {
    let sev = if self.config.strict_provenance { P0Critical } else { P2Info }
    self.push_finding({
      rule_id: "R08-UNVERIFIABLE-EVIDENCE",
      severity: sev,
      trajectory_id: "dataset",
      location: "turns",
      message: "Dataset contains zero assistant turns; answer-level provenance is not applicable" +
      (if self.config.strict_provenance {
        " (strict provenance mode: HOLD)"
      } else {
        ""
      }),
    })
  }

  let raw_score = 100 -
    self.p0_count * 25 -
    self.p1_count * 7 -
    self.p2_count * 2
  let score = if raw_score < 0 { 0 } else { raw_score }
  let verdict = if self.p0_count == 0 && score >= self.config.base.min_go_score {
    Go
  } else {
    Hold
  }
  let base_verdict = if self.p0_count == 0 &&
    score >= self.config.base.min_go_score {
    Go
  } else {
    Hold
  }

  // Release global tracking maps eagerly before returning final summary
  self.global_call_ids.clear()
  self.dup_call_ids.clear()
  self.first_verified_primary.clear()
  self.first_verified_extra.clear()

  Ok({
    base: {
      score,
      verdict: base_verdict,
      p0_count: self.p0_count,
      p1_count: self.p1_count,
      p2_count: self.p2_count,
      total_trajectories: self.total_trajectories,
      total_calls: self.total_calls,
      unique_valid_docs: self.unique_valid_docs,
      valid_content_bytes: self.valid_content_bytes,
      findings: self.findings,
    },
    verdict,
    score,
    p0_count: self.p0_count,
    p1_count: self.p1_count,
    p2_count: self.p2_count,
    summary: {
      total_assistant_turns: self.total_assistant_turns,
      turns_with_citations: self.turns_with_citations,
      turns_missing_citations: self.turns_missing_citations,
      total_citations: self.total_citations,
      verified_citations: self.verified_citations,
      unverifiable_citations: self.unverifiable_citations,
      failed_citations: self.failed_citations,
      clock_skew_tolerated_count: self.clock_skew_tolerated_count,
      not_applicable: self.total_assistant_turns == 0,
    },
    findings: self.findings,
    citation_results: [],
  })
}
