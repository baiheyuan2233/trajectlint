///|
/// Pure MoonBit incremental / streaming session for Answer-level Evidence Provenance
/// and base (R00-R07) auditing.
///
/// Design (B1 compact integer index):
/// - Maintains a SINGLE `Map[String, Int32]` from full exact `call_id` to compact index `0..C-1`.
/// - Stores each trajectory `id` once in `traj_ids`; citation edges live in flat `Int32` parallel arrays
///   with lazy `location` string construction only upon retroactive duplicate revocation.
/// - Reuses shared `audit_single_trajectory_base` and `audit_single_trajectory_provenance`
///   so streaming semantics match full-batch identically across all rules, severities, and priorities.
/// - Enforces strict state machine invariants:
///   - Poisoned error state is irrecoverable (subsequent `feed_jsonl` / `finish` fail and never return GO).
///   - `finish` is single-shot; `abort` is idempotent and releases all indexes eagerly.
///   - Empty leading chunks do not consume BOM detection.
///   - Long lines split across chunks accumulate in `pending_parts` without O(N^2) prefix copying.

///|
pub struct ProvenanceStreamSession {
  config : ProvenanceConfig
  base_only : Bool
  publishable_strict : Bool
  clean_id_cache : Map[String, Bool]
  max_findings : Int32
  mut line_no : Int32
  pending_parts : Array[String]
  mut bom_stripped : Bool
  mut failed_err : String?
  mut finished : Bool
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
  rule_counts : Map[String, Int32]
  // B2 two-pass mode: when `known_dup_set` is present, skip recording first-owner edges completely!
  known_dup_mode : Bool
  known_dup_set : Map[String, Bool]
  seen_in_b2 : Map[String, Bool]
  expect_snapshot : Bool
  exp_snap_len : Int64
  exp_snap_h1 : UInt64
  exp_snap_h2 : UInt64
  mut cur_snap_len : Int64
  mut cur_snap_h1 : UInt64
  mut cur_snap_h2 : UInt64
  // Single compact integer index (B1)
  call_id_to_idx : Map[String, Int32]
  traj_ids : Array[String]
  call_owner_traj : Array[Int32]
  call_flags : Array[Int32]
  call_edge_head : Array[Int32]
  // Flat parallel edge arrays (zero String allocation on clean citations)
  edge_next : Array[Int32]
  edge_turn_pos : Array[Int32]
  edge_cit_pos : Array[Int32]
  edge_call_pos : Array[Int32]
  edge_kind : Array[Int32]
  edge_fidx : Array[Int32]
  // Sparse maps (empty on typical clean inputs)
  edge_skew_fidx : Map[Int32, Int32]
  findings_removed : Map[Int32, Bool]
  findings : Array[Finding]
}

///|
pub fn ProvenanceStreamSession::new(
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
  max_findings~ : Int32 = 2000,
) -> ProvenanceStreamSession {
  {
    config,
    base_only: false,
    publishable_strict: false,
    clean_id_cache: Map([]),
    max_findings,
    line_no: 0,
    pending_parts: [],
    bom_stripped: false,
    failed_err: None,
    finished: false,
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
    rule_counts: Map([]),
    known_dup_mode: false,
    known_dup_set: Map([]),
    seen_in_b2: Map([]),
    expect_snapshot: false,
    exp_snap_len: 0L,
    exp_snap_h1: 0UL,
    exp_snap_h2: 0UL,
    cur_snap_len: 0L,
    cur_snap_h1: 14695981039346656037UL,
    cur_snap_h2: 0x243F6A8885A308D3UL,
    call_id_to_idx: Map([]),
    traj_ids: [],
    call_owner_traj: [],
    call_flags: [],
    call_edge_head: [],
    edge_next: [],
    edge_turn_pos: [],
    edge_cit_pos: [],
    edge_call_pos: [],
    edge_kind: [],
    edge_fidx: [],
    edge_skew_fidx: Map([]),
    findings_removed: Map([]),
    findings: [],
  }
}

///|
/// Create a streaming session for base (R00-R07) audit mode matching `audit_jsonl`.
pub fn ProvenanceStreamSession::new_base(
  config~ : AuditConfig = AuditConfig::default(),
  max_findings~ : Int32 = 2000,
) -> ProvenanceStreamSession {
  {
    ..ProvenanceStreamSession::new(
      config={ ..ProvenanceConfig::default(), base: config, },
      max_findings~,
    ),
    base_only: true,
  }
}

///|
/// Create a strict publishable single-pass streaming session (1:1 parity with `cli.mjs --stream --provenance-strict`).
/// Enforces field allowlists, clean identifiers, Int32 bounds, and all-key duplicate JSON rejection natively in MoonBit.
pub fn ProvenanceStreamSession::new_publishable(
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
  max_findings~ : Int32 = 2000,
) -> ProvenanceStreamSession {
  {
    ..ProvenanceStreamSession::new(
      config={ ..config, strict_provenance: true, },
      max_findings~,
    ),
    publishable_strict: true,
  }
}

///|
/// Create a B2 Pass-2 streaming session with an exact pre-scanned duplicate `call_id` set
/// bound to a 128-bit raw input snapshot digest + length.
/// `finish()` refuses to return ANY report or statistics if Pass-2 bytes differ from Pass 1.
pub fn ProvenanceStreamSession::new_with_known_dups_snapshot(
  known_dups : Array[String],
  exp_snap_len : Int64,
  exp_snap_h1 : UInt64,
  exp_snap_h2 : UInt64,
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
  max_findings~ : Int32 = 2000,
  publishable_strict~ : Bool = false,
) -> ProvenanceStreamSession {
  let kd : Map[String, Bool] = Map([])
  for i = 0; i < known_dups.length(); i = i + 1 {
    kd.set(known_dups[i], true)
  }
  {
    ..ProvenanceStreamSession::new(config~, max_findings~),
    publishable_strict,
    known_dup_mode: true,
    known_dup_set: kd,
    expect_snapshot: true,
    exp_snap_len,
    exp_snap_h1,
    exp_snap_h2,
  }
}

///|
/// Create a B2 Pass-2 streaming session with an exact pre-scanned duplicate `call_id` set
/// (**trusted internal low-level constructor — NO snapshot verification**).
/// Callers passing stale or incomplete `known_dups` can observe silently incorrect counts.
/// Prefer `B2TwoPassSession` (snapshot-verified two-pass streaming) or `ProvenanceStreamSession::new`
/// (single-pass default). Planned for deprecation/removal in `v0.3.0`.
pub fn ProvenanceStreamSession::new_with_known_dups(
  known_dups : Array[String],
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
  max_findings~ : Int32 = 2000,
) -> ProvenanceStreamSession {
  let kd : Map[String, Bool] = Map([])
  for i = 0; i < known_dups.length(); i = i + 1 {
    kd.set(known_dups[i], true)
  }
  {
    ..ProvenanceStreamSession::new(config~, max_findings~),
    known_dup_mode: true,
    known_dup_set: kd,
  }
}

///|
pub fn ProvenanceStreamSession::truncated_findings_count(
  self : ProvenanceStreamSession,
) -> Int32 {
  self.truncated_findings
}

///|
/// Return a snapshot of exact pre-truncation per-rule counts (accounting for retroactive revocations).
pub fn ProvenanceStreamSession::rule_counts_snapshot(
  self : ProvenanceStreamSession,
) -> Map[String, Int32] {
  let out : Map[String, Int32] = Map([])
  for kv in self.rule_counts.iter() {
    if kv.1 > 0 {
      out.set(kv.0, kv.1)
    }
  }
  out
}

///|
/// Eagerly release all indexes and pending buffers (idempotent).
pub fn ProvenanceStreamSession::abort(self : ProvenanceStreamSession) -> Unit {
  if !self.finished && self.failed_err is None {
    self.failed_err = Some("stream session aborted")
  }
  self.release_indexes()
}

///|
fn ProvenanceStreamSession::release_indexes(
  self : ProvenanceStreamSession,
) -> Unit {
  self.pending_parts.clear()
  self.known_dup_set.clear()
  self.seen_in_b2.clear()
  self.call_id_to_idx.clear()
  self.traj_ids.clear()
  self.call_owner_traj.clear()
  self.call_flags.clear()
  self.call_edge_head.clear()
  self.edge_next.clear()
  self.edge_turn_pos.clear()
  self.edge_cit_pos.clear()
  self.edge_call_pos.clear()
  self.edge_kind.clear()
  self.edge_fidx.clear()
  self.edge_skew_fidx.clear()
  self.findings_removed.clear()
  self.clean_id_cache.clear()
}

///|
fn ProvenanceStreamSession::poison(
  self : ProvenanceStreamSession,
  err : String,
) -> String {
  self.failed_err = Some(err)
  self.release_indexes()
  self.findings.clear()
  self.rule_counts.clear()
  err
}

///|
/// Push a finding respecting `ignored_rules` and `max_findings`.
/// Returns `>= 0` index in `self.findings`, `-2` if truncated, or `-3` if ignored.
fn ProvenanceStreamSession::push_finding(
  self : ProvenanceStreamSession,
  f : Finding,
) -> Int32 {
  if is_rule_ignored(self.config.base.ignored_rules, f.rule_id) {
    return -3
  }
  let prev = match self.rule_counts.get(f.rule_id) {
    Some(n) => n
    None => 0
  }
  self.rule_counts.set(f.rule_id, prev + 1)
  match f.severity {
    P0Critical => self.p0_count = self.p0_count + 1
    P1Warning => self.p1_count = self.p1_count + 1
    P2Info => self.p2_count = self.p2_count + 1
  }
  if self.findings.length() < self.max_findings {
    let idx = self.findings.length()
    self.findings.push(f)
    idx
  } else {
    self.truncated_findings = self.truncated_findings + 1
    -2
  }
}

///|
fn ProvenanceStreamSession::remove_finding(
  self : ProvenanceStreamSession,
  fidx : Int32,
  sev : Severity,
  rule_id : String,
) -> Unit {
  if fidx == -3 || fidx == -1 {
    return
  }
  match self.rule_counts.get(rule_id) {
    Some(n) =>
      if n > 1 {
        self.rule_counts.set(rule_id, n - 1)
      } else {
        self.rule_counts.remove(rule_id)
      }
    None => ()
  }
  match sev {
    P0Critical => if self.p0_count > 0 { self.p0_count = self.p0_count - 1 }
    P1Warning => if self.p1_count > 0 { self.p1_count = self.p1_count - 1 }
    P2Info => if self.p2_count > 0 { self.p2_count = self.p2_count - 1 }
  }
  if fidx >= 0 {
    self.findings_removed.set(fidx, true)
  } else if fidx == -2 {
    if self.truncated_findings > 0 {
      self.truncated_findings = self.truncated_findings - 1
    }
  }
}

///|
/// Retroactively downgrade all first-owner citation edges for a call_id now known to collide
/// across trajectories, matching full-batch priority (`duplicate_call_ids` checked first!).
fn ProvenanceStreamSession::revoke_edges(
  self : ProvenanceStreamSession,
  call_idx : Int32,
) -> Unit {
  let flags = self.call_flags[call_idx]
  if (flags & 2) != 0 {
    return
  }
  self.call_flags[call_idx] = flags | 2
  let owner_tid = self.traj_ids[self.call_owner_traj[call_idx]]
  let strict = self.config.strict_provenance
  let mut e = self.call_edge_head[call_idx]
  while e != -1 {
    let tp = self.edge_turn_pos[e]
    let cp = self.edge_cit_pos[e]
    let kp = self.edge_call_pos[e]
    let kind_raw = self.edge_kind[e]
    let base_kind = kind_raw & 7
    let has_skew = (kind_raw & edge_flag_has_skew) != 0
    let fidx = self.edge_fidx[e]
    if has_skew {
      if self.clock_skew_tolerated_count > 0 {
        self.clock_skew_tolerated_count = self.clock_skew_tolerated_count - 1
      }
      match self.edge_skew_fidx.get(e) {
        Some(sfidx) => {
          self.remove_finding(sfidx, P2Info, "R08-CLOCK-SKEW-TOLERATED")
          self.edge_skew_fidx.remove(e)
        }
        None => ()
      }
    }
    if base_kind == edge_kind_unverifiable {
      // Already accounted as unverifiable with R08-UNVERIFIABLE-EVIDENCE at exact same location/severity.
      e = self.edge_next[e]
      continue
    }
    if base_kind == edge_kind_verified {
      if self.verified_citations > 0 {
        self.verified_citations = self.verified_citations - 1
      }
    } else if base_kind == edge_kind_failed_future {
      if self.failed_citations > 0 {
        self.failed_citations = self.failed_citations - 1
      }
      self.remove_finding(fidx, P0Critical, "R08-FUTURE-EVIDENCE")
    } else if base_kind == edge_kind_failed_body {
      if self.failed_citations > 0 {
        self.failed_citations = self.failed_citations - 1
      }
      self.remove_finding(fidx, P0Critical, "R08-FAILED-EVIDENCE")
    } else if base_kind == edge_kind_failed_stale {
      if self.failed_citations > 0 {
        self.failed_citations = self.failed_citations - 1
      }
      self.remove_finding(fidx, P1Warning, "R08-STALE-FAILED-REF")
    } else if base_kind == edge_kind_failed_lifecycle {
      if self.failed_citations > 0 {
        self.failed_citations = self.failed_citations - 1
      }
      // Pass-1 R08-INVALID-ASYNC-LIFECYCLE finding stays emitted (matches full-batch!)
    }
    self.unverifiable_citations = self.unverifiable_citations + 1
    let _ = self.push_finding({
      rule_id: "R08-UNVERIFIABLE-EVIDENCE",
      severity: unverifiable_severity(strict),
      trajectory_id: owner_tid,
      location: make_citation_loc(tp, cp, kp),
      message: unverifiable_message(AmbiguousDuplicateCallId, strict),
    })
    e = self.edge_next[e]
  }
  self.call_edge_head[call_idx] = -1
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
  if self.base_only {
    let traj = match parse_trajectory_json(trimmed) {
      Ok(v) => v
      Err(e) =>
        return Err(self.poison("line " + self.line_no.to_string() + ": " + e))
    }
    let traj_idx = self.traj_ids.length()
    self.traj_ids.push(traj.id)
    let base_findings : Array[Finding] = []
    let (c, d, b) = audit_single_trajectory_base(
      traj,
      self.config.base,
      Map([]),
      Map([]),
      false,
      fn(cid) {
        match self.call_id_to_idx.get(cid) {
          Some(idx) => {
            let _ = traj_idx
            self.call_flags[idx] = self.call_flags[idx] | 1
            true
          }
          None => {
            let new_idx = self.call_owner_traj.length()
            self.call_id_to_idx.set(cid, new_idx)
            self.call_owner_traj.push(traj_idx)
            self.call_flags.push(0)
            self.call_edge_head.push(-1)
            false
          }
        }
      },
      base_findings,
    )
    self.total_trajectories = self.total_trajectories + 1
    self.total_calls = self.total_calls + c
    self.unique_valid_docs = self.unique_valid_docs + d
    self.valid_content_bytes = self.valid_content_bytes + b
    for fi = 0; fi < base_findings.length(); fi = fi + 1 {
      let _ = self.push_finding(base_findings[fi])
    }
    return Ok(())
  }

  let pt = if self.publishable_strict {
    match
      parse_publishable_trajectory_json(
        trimmed,
        clean_id_cache=self.clean_id_cache,
      ) {
      Ok(v) => v
      Err(e) =>
        return Err(self.poison("line " + self.line_no.to_string() + ": " + e))
    }
  } else {
    match parse_provenance_trajectory_json(trimmed) {
      Ok(v) => v
      Err(e) =>
        return Err(self.poison("line " + self.line_no.to_string() + ": " + e))
    }
  }
  let traj = pt.trajectory
  let prov = pt.provenance
  let traj_idx = if self.known_dup_mode {
    0
  } else {
    let idx = self.traj_ids.length()
    self.traj_ids.push(traj.id)
    idx
  }

  let amap : Map[String, Bool] = Map([])
  let pmap : Map[String, String] = Map([])
  if prov.call_meta.length() > 0 {
    for mi = 0; mi < prov.call_meta.length(); mi = mi + 1 {
      let cm = prov.call_meta[mi]
      if cm.execution_mode is Async {
        amap.set(cm.call_id, true)
      }
      if cm.parallel_group != "" {
        pmap.set(cm.call_id, cm.parallel_group)
      }
    }
  }

  let base_findings : Array[Finding] = []
  let local_cid_idx : Map[String, Int32] = Map([])
  let (c, d, b) = if self.known_dup_mode {
    audit_single_trajectory_base(
      traj,
      self.config.base,
      amap,
      pmap,
      self.config.allow_parallel_calls,
      fn(cid) {
        if !self.known_dup_set.contains(cid) {
          false
        } else if self.seen_in_b2.contains(cid) {
          true
        } else {
          self.seen_in_b2.set(cid, true)
          false
        }
      },
      base_findings,
    )
  } else {
    audit_single_trajectory_base(
      traj,
      self.config.base,
      amap,
      pmap,
      self.config.allow_parallel_calls,
      fn(cid) {
        match self.call_id_to_idx.get(cid) {
          Some(idx) => {
            local_cid_idx.set(cid, idx)
            self.call_flags[idx] = self.call_flags[idx] | 1
            if self.call_owner_traj[idx] != traj_idx &&
              (self.call_flags[idx] & 2) == 0 {
              self.revoke_edges(idx)
            }
            true
          }
          None => {
            let new_idx = self.call_owner_traj.length()
            self.call_id_to_idx.set(cid, new_idx)
            local_cid_idx.set(cid, new_idx)
            self.call_owner_traj.push(traj_idx)
            self.call_flags.push(0)
            self.call_edge_head.push(-1)
            false
          }
        }
      },
      base_findings,
    )
  }
  self.total_trajectories = self.total_trajectories + 1
  self.total_calls = self.total_calls + c
  self.unique_valid_docs = self.unique_valid_docs + d
  self.valid_content_bytes = self.valid_content_bytes + b

  let sc = if self.known_dup_mode {
    audit_single_trajectory_provenance(
      pt,
      self.config,
      base_findings,
      fn(cid) { self.known_dup_set.contains(cid) },
      None,
      fn(f) { self.push_finding(f) },
      fn(_cid, _tp, _cp, _kp, _kind, _mf, _sf) { () },
    )
  } else {
    audit_single_trajectory_provenance(
      pt,
      self.config,
      base_findings,
      fn(cid) {
        match local_cid_idx.get(cid) {
          Some(idx) => (self.call_flags[idx] & 1) != 0
          None => false
        }
      },
      None,
      fn(f) { self.push_finding(f) },
      fn(cid, tp, cp, kp, kind_with_skew, main_fidx, skew_fidx) {
        match local_cid_idx.get(cid) {
          Some(idx) =>
            if self.call_owner_traj[idx] == traj_idx &&
              (self.call_flags[idx] & 1) == 0 {
              let e_idx = self.edge_next.length()
              self.edge_next.push(self.call_edge_head[idx])
              self.edge_turn_pos.push(tp)
              self.edge_cit_pos.push(cp)
              self.edge_call_pos.push(kp)
              self.edge_kind.push(kind_with_skew)
              self.edge_fidx.push(main_fidx)
              if skew_fidx != -1 {
                self.edge_skew_fidx.set(e_idx, skew_fidx)
              }
              self.call_edge_head[idx] = e_idx
            }
          None => ()
        }
      },
    )
  }

  self.total_assistant_turns = self.total_assistant_turns +
    sc.total_assistant_turns
  self.turns_with_citations = self.turns_with_citations +
    sc.turns_with_citations
  self.turns_missing_citations = self.turns_missing_citations +
    sc.turns_missing_citations
  self.total_citations = self.total_citations + sc.total_citations
  self.verified_citations = self.verified_citations + sc.verified_citations
  self.unverifiable_citations = self.unverifiable_citations +
    sc.unverifiable_citations
  self.failed_citations = self.failed_citations + sc.failed_citations
  self.clock_skew_tolerated_count = self.clock_skew_tolerated_count +
    sc.clock_skew_tolerated_count
  Ok(())
}

///|
fn ProvenanceStreamSession::drain_pending(
  self : ProvenanceStreamSession,
  suffix : String,
) -> String {
  if self.pending_parts.length() == 0 {
    return suffix
  }
  let buf = StringBuilder()
  for i = 0; i < self.pending_parts.length(); i = i + 1 {
    buf.write_string(self.pending_parts[i])
  }
  buf.write_string(suffix)
  self.pending_parts.clear()
  buf.to_string()
}

///|
/// Feed an arbitrary UTF-8 JSONL chunk (may split lines across chunk boundaries).
/// Empty leading chunks do not consume BOM detection; long lines accumulate without O(N^2) copies.
pub fn ProvenanceStreamSession::feed_jsonl(
  self : ProvenanceStreamSession,
  chunk : String,
) -> Result[Unit, String] {
  match self.failed_err {
    Some(e) => return Err(e)
    None => ()
  }
  if self.finished {
    return Err("stream session already finished")
  }
  if chunk == "" {
    return Ok(())
  }
  let mut data = chunk
  if !self.bom_stripped {
    data = strip_bom(data)
    self.bom_stripped = true
    if data == "" {
      return Ok(())
    }
  }
  if self.expect_snapshot {
    let (nl, nh1, nh2) = snapshot_hash_update(
      data,
      self.cur_snap_len,
      self.cur_snap_h1,
      self.cur_snap_h2,
    )
    self.cur_snap_len = nl
    self.cur_snap_h1 = nh1
    self.cur_snap_h2 = nh2
  }
  let mut first = true
  let mut prev = ""
  let mut has_prev = false
  for part in data.split("\n") {
    let s = part.to_owned()
    if has_prev {
      let line = if first {
        first = false
        self.drain_pending(prev)
      } else {
        prev
      }
      match self.process_line(line) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    }
    prev = s
    has_prev = true
  }
  if has_prev && prev != "" {
    self.pending_parts.push(prev)
  }
  Ok(())
}

///|
/// Flush trailing line (without requiring trailing newline) and finalize aggregate report.
/// Single-shot: calling `finish` after an error or after a prior `finish` returns `Err`.
pub fn ProvenanceStreamSession::finish(
  self : ProvenanceStreamSession,
) -> Result[ProvenanceAuditReport, String] {
  match self.failed_err {
    Some(e) => return Err(e)
    None => ()
  }
  if self.finished {
    return Err("stream session already finished")
  }
  let tail = self.drain_pending("")
  if tail.trim().to_owned() != "" {
    match self.process_line(tail) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  }
  if self.expect_snapshot &&
    (
      self.cur_snap_len != self.exp_snap_len ||
      self.cur_snap_h1 != self.exp_snap_h1 ||
      self.cur_snap_h2 != self.exp_snap_h2
    ) {
    return Err(self.poison("B2 pass 1 / pass 2 snapshot mismatch"))
  }
  self.finished = true

  if self.total_trajectories == 0 {
    let _ = self.push_finding({
      rule_id: "R00-EMPTY-DATASET",
      severity: P0Critical,
      trajectory_id: "dataset",
      location: "dataset",
      message: "Input dataset contains zero trajectories",
    })
  }

  let final_findings : Array[Finding] = if self.findings_removed.length() == 0 {
    self.findings
  } else {
    let out : Array[Finding] = []
    for i = 0; i < self.findings.length(); i = i + 1 {
      if !self.findings_removed.contains(i) {
        out.push(self.findings[i])
      }
    }
    out
  }
  let total_active = self.p0_count + self.p1_count + self.p2_count
  self.truncated_findings = if total_active > final_findings.length() {
    total_active - final_findings.length()
  } else {
    0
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

  self.release_indexes()

  Ok({
    base: {
      score,
      verdict,
      p0_count: self.p0_count,
      p1_count: self.p1_count,
      p2_count: self.p2_count,
      total_trajectories: self.total_trajectories,
      total_calls: self.total_calls,
      unique_valid_docs: self.unique_valid_docs,
      valid_content_bytes: self.valid_content_bytes,
      findings: final_findings,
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
    findings: final_findings,
    citation_results: [],
  })
}
