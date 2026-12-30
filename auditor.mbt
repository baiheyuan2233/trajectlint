///|
/// Helper: validate that a turn role is strictly one of the canonical lowercase roles.
/// ("event" is permitted for OTLP span projections.)
fn is_valid_role(role : String) -> Bool {
  role == "user" ||
  role == "assistant" ||
  role == "system" ||
  role == "tool" ||
  role == "event"
}

///|
/// Helper: validate canonical overall_status values.
fn is_valid_overall_status(s : String) -> Bool {
  let lower = to_ascii_lower(s)
  lower == "success" || lower == "partial" || lower == "failed"
}

///|
/// Run all 4 privacy/secret detectors uniformly on any text field using a single shared `Array[Char]`,
/// never echoing raw values.
fn scan_field_pii(
  findings : Array[Finding],
  traj_id : String,
  field_loc : String,
  text : String,
) -> Unit {
  if text == "" {
    return
  }
  let chars = text.to_array()
  let ips = find_ipv4_spans(chars)
  for i = 0; i < ips.length(); i = i + 1 {
    findings.push({
      rule_id: "R06-PII-IP",
      severity: P0Critical,
      trajectory_id: traj_id,
      location: field_loc,
      message: "Unredacted IPv4 address detected",
    })
  }
  let emails = find_email_spans(chars, default_allowed_email_domains())
  for i = 0; i < emails.length(); i = i + 1 {
    findings.push({
      rule_id: "R06-PII-EMAIL",
      severity: P0Critical,
      trajectory_id: traj_id,
      location: field_loc,
      message: "Private email address detected",
    })
  }
  let paths = find_local_path_spans(chars)
  for i = 0; i < paths.length(); i = i + 1 {
    findings.push({
      rule_id: "R06-PII-PATH",
      severity: P0Critical,
      trajectory_id: traj_id,
      location: field_loc,
      message: "Local filesystem path detected",
    })
  }
  let secret_res = scan_secrets_unified(chars)
  for i = 0; i < secret_res.spans.length(); i = i + 1 {
    findings.push({
      rule_id: "R06-SECRET",
      severity: P0Critical,
      trajectory_id: traj_id,
      location: field_loc,
      message: "Credential or secret token detected",
    })
  }
  if secret_res.uncertain {
    findings.push({
      rule_id: "R06-UNCERTAIN-BOUNDARY",
      severity: P0Critical,
      trajectory_id: traj_id,
      location: field_loc,
      message: "Sensitive construct has uncertain boundary (truncated PEM or unclosed/malformed JSON secret); conservative HOLD",
    })
  }
}

///|
/// Shared per-trajectory base audit (R00-R07) used identically by full-batch and streaming modes.
/// Calls `is_dup_call(call_id)` exactly once per tool_call occurrence to check & record global uniqueness.
/// Returns `(calls, unique_valid_docs, valid_content_bytes)`.
fn audit_single_trajectory_base(
  traj : Trajectory,
  config : AuditConfig,
  traj_async : Map[String, Bool],
  traj_pgroups : Map[String, String],
  allow_parallel_calls : Bool,
  is_dup_call : (String) -> Bool,
  findings : Array[Finding],
) -> (Int32, Int32, Int32) {
  let mut total_calls = 0
  let mut unique_valid_docs = 0
  let mut valid_content_bytes = 0
  let traj_call_ids : Map[String, Bool] = Map([])
  let seen_content_by_fp : Map[String, Array[String]] = Map([])
  let traj_domains : Map[String, Bool] = Map([])
  let response_deltas : Array[Int64] = []
  let mut last_user_ms : AuditInstant? = None
  let mut prev_turn_ms : AuditInstant? = None
  let mut prev_turn_index = 0
  let mut has_partial_call = false
  let failed_calls : Array[(String, String, AuditInstant?)] = []
  // O(C) index keyed by (tool_name, url) replacing previous O(F * S) nested recovery scan
  let max_success_start_by_target : Map[String, AuditInstant] = Map([])
  let mut valid_user_turns = 0
  let mut all_event_turns = traj.turns.length() > 0
  let mut any_tool_calls = false

  // R00: Validate overall_status enum
  if !is_valid_overall_status(traj.overall_status) {
    findings.push({
      rule_id: "R00-INVALID-OVERALL-STATUS",
      severity: P0Critical,
      trajectory_id: traj.id,
      location: "overall_status",
      message: "Invalid overall_status value (expected 'success', 'partial', or 'failed')",
    })
  }

  // R00: Trajectory must not have empty turns
  if traj.turns.length() == 0 {
    findings.push({
      rule_id: "R00-EMPTY-TURNS",
      severity: P0Critical,
      trajectory_id: traj.id,
      location: "turns",
      message: "Trajectory contains zero turns",
    })
  }

  // Scan unresolved_items for PII leaks
  for ui = 0; ui < traj.unresolved_items.length(); ui = ui + 1 {
    scan_field_pii(
      findings,
      traj.id,
      "unresolved_items[" + (ui + 1).to_string() + "]",
      traj.unresolved_items[ui],
    )
  }

  for k = 0; k < traj.turns.length(); k = k + 1 {
    let turn = traj.turns[k]
    // Never embed raw turn.role into location to avoid echoing sentinel/invalid roles
    let loc = "turn[" + (k + 1).to_string() + "]"

    // R00: Strict turn_index validation (>= 1 and strictly increasing)
    if turn.turn_index < 1 || turn.turn_index <= prev_turn_index {
      findings.push({
        rule_id: "R00-INVALID-TURN-INDEX",
        severity: P0Critical,
        trajectory_id: traj.id,
        location: loc + ".turn_index",
        message: "turn_index must be >= 1 and strictly increasing",
      })
    }
    prev_turn_index = turn.turn_index

    if turn.role != "event" {
      all_event_turns = false
    }
    if turn.tool_calls.length() > 0 {
      any_tool_calls = true
    }

    // R00: Strict canonical lowercase role check (never echoes raw invalid role)
    if !is_valid_role(turn.role) {
      findings.push({
        rule_id: "R00-INVALID-ROLE",
        severity: P0Critical,
        trajectory_id: traj.id,
        location: loc + ".role",
        message: "Non-canonical or unknown turn role (expected lowercase 'user', 'assistant', 'system', 'tool', or 'event')",
      })
    }

    // Parse turn timestamp
    let turn_ms : AuditInstant? = match parse_audit_instant(turn.timestamp) {
      Ok(ms) => Some(ms)
      Err(_) => {
        findings.push({
          rule_id: "R01-TS-FORMAT",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: loc + ".timestamp",
          message: "Invalid ISO-8601 turn timestamp",
        })
        None
      }
    }

    // Check monotonic turn order
    match (prev_turn_ms, turn_ms) {
      (Some(p), Some(cur)) =>
        if cur < p {
          findings.push({
            rule_id: "R01-TURN-ORDER",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc + ".timestamp",
            message: "Turn timestamp moved backwards relative to previous turn",
          })
        }
      _ => ()
    }
    if turn_ms is Some(_) {
      prev_turn_ms = turn_ms
    }

    if turn.role == "user" {
      if turn.content.trim().to_owned() != "" {
        valid_user_turns = valid_user_turns + 1
      }
      last_user_ms = turn_ms
    } else if turn.role == "assistant" {
      match (last_user_ms, turn_ms) {
        (Some(u_ms), Some(a_ms)) =>
          if a_ms >= u_ms {
            response_deltas.push(a_ms.ms - u_ms.ms)
          }
        _ => ()
      }
      if config.check_coaching_phrases {
        let coached = find_coaching_phrases(turn.content)
        for ci = 0; ci < coached.length(); ci = ci + 1 {
          findings.push({
            rule_id: "R06-COACHING",
            severity: P1Warning,
            trajectory_id: traj.id,
            location: loc + ".content",
            message: "Assistant message contains scripted turn-padding / coaching phrase",
          })
        }
      }
    }

    // Uniform 4-detector PII scan on turn.content
    scan_field_pii(findings, traj.id, loc + ".content", turn.content)

    // R00: Tool calls require a preceding valid user timestamp anchor
    if turn.tool_calls.length() > 0 && last_user_ms is None {
      findings.push({
        rule_id: "R00-MISSING-USER-ANCHOR",
        severity: P0Critical,
        trajectory_id: traj.id,
        location: loc + ".tool_calls",
        message: "Tool calls present without any preceding valid 'user' turn timestamp anchor",
      })
    }

    // Audit each tool call in this turn
    let mut prev_call_end : AuditInstant? = None
    let mut prev_call_group = ""
    for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
      let tc = turn.tool_calls[ci]
      total_calls = total_calls + 1
      // Never embed raw tc.call_id into location or message (prevents identifier echoing)
      let cloc = loc + ".call[" + (ci + 1).to_string() + "]"
      let is_async = match traj_async.get(tc.call_id) {
        Some(true) => true
        _ => false
      }
      let cur_group = match traj_pgroups.get(tc.call_id) {
        Some(g) => g
        None => ""
      }

      // R02: Global unique call_id
      if is_dup_call(tc.call_id) {
        findings.push({
          rule_id: "R02-DUP-CALL-ID",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: cloc + ".call_id",
          message: "Duplicate call_id detected across dataset",
        })
      }
      traj_call_ids.set(tc.call_id, true)

      // R01: Causal timestamps for tool calls
      let start_res = parse_audit_instant(tc.started_at)
      let end_res = parse_audit_instant(tc.finished_at)
      match (start_res, end_res) {
        (Ok(s_ms), Ok(e_ms)) => {
          if e_ms < s_ms {
            findings.push({
              rule_id: "R01-CALL-INVERTED",
              severity: P0Critical,
              trajectory_id: traj.id,
              location: cloc + ".finished_at",
              message: "Tool finished_at is earlier than started_at",
            })
          }
          match last_user_ms {
            Some(u_ms) =>
              if s_ms < u_ms {
                findings.push({
                  rule_id: "R01-BEFORE-USER",
                  severity: P0Critical,
                  trajectory_id: traj.id,
                  location: cloc + ".started_at",
                  message: "Causal violation: tool started_at precedes user prompt timestamp",
                })
              }
            None => ()
          }
          match turn_ms {
            Some(a_ms) =>
              if !is_async && e_ms > a_ms {
                findings.push({
                  rule_id: "R01-AFTER-ASSISTANT",
                  severity: P0Critical,
                  trajectory_id: traj.id,
                  location: cloc + ".finished_at",
                  message: "Causal violation: tool finished_at is later than assistant response timestamp",
                })
              }
            None => ()
          }
          let same_parallel_group = cur_group != "" &&
            cur_group == prev_call_group
          if !is_async {
            match prev_call_end {
              Some(pe) =>
                if !allow_parallel_calls && !same_parallel_group && s_ms < pe {
                  findings.push({
                    rule_id: "R01-CALL-OVERLAP",
                    severity: P1Warning,
                    trajectory_id: traj.id,
                    location: cloc + ".started_at",
                    message: "Sequential tool calls overlap in timestamps within the same turn",
                  })
                }
              None => ()
            }
            prev_call_end = Some(e_ms)
            prev_call_group = cur_group
          }
        }
        _ =>
          findings.push({
            rule_id: "R01-CALL-TS-FORMAT",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: cloc,
            message: "Invalid started_at or finished_at ISO-8601 timestamp",
          })
      }

      // R05: HTTP status range & semantic conflict with CallStatus
      if tc.http_status < 0 || tc.http_status > 599 {
        findings.push({
          rule_id: "R05-HTTP-STATUS-RANGE",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: cloc + ".http_status",
          message: "http_status out of valid range (0 or 100..599)",
        })
      }
      match tc.status {
        Success => {
          let mut is_valid_doc = true
          if tc.http_status >= 400 ||
            (tc.http_status > 0 && tc.http_status < 200) {
            is_valid_doc = false
            findings.push({
              rule_id: "R05-HTTP-STATUS-CONFLICT",
              severity: P0Critical,
              trajectory_id: traj.id,
              location: cloc + ".http_status",
              message: "Tool call marked 'success' despite non-2xx/3xx HTTP status (" +
              tc.http_status.to_string() +
              ")",
            })
          }
          let actual_bytes = utf8_byte_len(tc.content)
          if tc.reported_bytes != actual_bytes {
            findings.push({
              rule_id: "R04-BYTE-MISMATCH",
              severity: P1Warning,
              trajectory_id: traj.id,
              location: cloc + ".reported_bytes",
              message: "Reported bytes (" +
              tc.reported_bytes.to_string() +
              ") != actual UTF-8 bytes (" +
              actual_bytes.to_string() +
              ")",
            })
          }
          if actual_bytes < config.min_valid_content_bytes {
            is_valid_doc = false
            findings.push({
              rule_id: "R04-TINY-CONTENT",
              severity: P1Warning,
              trajectory_id: traj.id,
              location: cloc + ".content",
              message: "Success call has suspiciously small body (" +
              actual_bytes.to_string() +
              " B); likely SPA shell or empty page",
            })
          }
          let lower_body = to_ascii_lower(tc.content)
          if has_truncation_marker_lower(lower_body) {
            is_valid_doc = false
            findings.push({
              rule_id: "R04-TRUNCATED",
              severity: P0Critical,
              trajectory_id: traj.id,
              location: cloc + ".content",
              message: "Extracted document contains hard truncation marker",
            })
          }
          if has_nav_chrome_lower(lower_body) {
            findings.push({
              rule_id: "R04-NAV-CHROME",
              severity: P1Warning,
              trajectory_id: traj.id,
              location: cloc + ".content",
              message: "Extracted body starts with navigation chrome",
            })
          }
          if is_spa_or_challenge_shell_lower(lower_body) {
            is_valid_doc = false
            findings.push({
              rule_id: "R04-SPA-SHELL",
              severity: P1Warning,
              trajectory_id: traj.id,
              location: cloc + ".content",
              message: "JS challenge or SPA shell mislabeled as 'success' instead of 'partial'",
            })
          }
          if is_valid_doc {
            match start_res {
              Ok(s_ms) =>
                if tc.url != "" {
                  let tkey = tc.tool_name + "\u{0000}" + tc.url
                  match max_success_start_by_target.get(tkey) {
                    Some(prev_max) =>
                      if s_ms > prev_max {
                        max_success_start_by_target.set(tkey, s_ms)
                      }
                    None => max_success_start_by_target.set(tkey, s_ms)
                  }
                }
              Err(_) => ()
            }
            let fp = content_fingerprint(tc.content)
            let mut is_exact_dup = false
            match seen_content_by_fp.get(fp) {
              Some(bodies) => {
                for bi = 0; bi < bodies.length(); bi = bi + 1 {
                  if bodies[bi] == tc.content {
                    is_exact_dup = true
                    break
                  }
                }
                if !is_exact_dup {
                  bodies.push(tc.content)
                }
              }
              None => seen_content_by_fp.set(fp, [tc.content])
            }
            if is_exact_dup {
              findings.push({
                rule_id: "R04-DUP-CONTENT",
                severity: P1Warning,
                trajectory_id: traj.id,
                location: cloc + ".content",
                message: "Duplicate document body identical to earlier call (fingerprint " +
                fp +
                ")",
              })
            } else {
              unique_valid_docs = unique_valid_docs + 1
              valid_content_bytes = valid_content_bytes + actual_bytes
              let host = extract_host(tc.url)
              if host != "" {
                traj_domains.set(host, true)
              }
            }
          }
        }
        Partial => has_partial_call = true
        Failed => {
          let fail_end : AuditInstant? = match end_res {
            Ok(ms) => Some(ms)
            Err(_) => None
          }
          failed_calls.push((tc.tool_name, tc.url, fail_end))
          if tc.error_snippet.trim().to_owned() == "" {
            findings.push({
              rule_id: "R05-EMPTY-ERR-SNIPPET",
              severity: P1Warning,
              trajectory_id: traj.id,
              location: cloc + ".error_snippet",
              message: "Failed call (HTTP " +
              tc.http_status.to_string() +
              ") has empty error_snippet; preserve sanitized error evidence",
            })
          }
        }
      }

      // R06: Uniform 4-detector PII/secret scan across url, content, and error_snippet
      scan_field_pii(findings, traj.id, cloc + ".url", tc.url)
      scan_field_pii(findings, traj.id, cloc + ".content", tc.content)
      scan_field_pii(
        findings,
        traj.id,
        cloc + ".error_snippet",
        tc.error_snippet,
      )
    }
  }

  // R00: Non-OTLP trajectories must contain at least one substantive 'user' turn
  let is_otlp_event_only = all_event_turns && !any_tool_calls
  if traj.turns.length() > 0 && !is_otlp_event_only && valid_user_turns == 0 {
    findings.push({
      rule_id: "R00-NO-USER-TURN",
      severity: P0Critical,
      trajectory_id: traj.id,
      location: "turns",
      message: "Trajectory contains zero substantive 'user' turns",
    })
  }

  // R02: Check orphan provenance call_id references (never echo raw reference ID)
  for ri = 0; ri < traj.referenced_call_ids.length(); ri = ri + 1 {
    let ref_id = traj.referenced_call_ids[ri]
    if !traj_call_ids.contains(ref_id) {
      findings.push({
        rule_id: "R02-ORPHAN-REF",
        severity: P0Critical,
        trajectory_id: traj.id,
        location: "referenced_call_ids[" + (ri + 1).to_string() + "]",
        message: "Provenance references non-existent call_id",
      })
    }
  }

  // R03: Detect mechanical constant response intervals
  if config.check_mechanical_intervals && response_deltas.length() >= 3 {
    let first = response_deltas[0]
    let mut all_equal = true
    for di = 1; di < response_deltas.length(); di = di + 1 {
      if response_deltas[di] != first {
        all_equal = false
        break
      }
    }
    if all_equal {
      findings.push({
        rule_id: "R03-MECHANICAL-INTERVAL",
        severity: P1Warning,
        trajectory_id: traj.id,
        location: "turns",
        message: "All " +
        response_deltas.length().to_string() +
        " assistant turns have identical latency (" +
        first.to_string() +
        " ms); likely scripted/synthetic timestamps",
      })
    }
  }

  // R05: Task-level overall_status consistency (O(C) via per-(tool_name, url) max_success_start_ms)
  let mut has_unrecovered_failure = has_partial_call
  for fi = 0; fi < failed_calls.length(); fi = fi + 1 {
    let (f_tool, f_url, f_end_opt) = failed_calls[fi]
    let mut recovered = false
    if f_url != "" {
      let tkey = f_tool + "\u{0000}" + f_url
      match (f_end_opt, max_success_start_by_target.get(tkey)) {
        (Some(f_end), Some(s_max)) => if s_max >= f_end { recovered = true }
        _ => ()
      }
    }
    if !recovered {
      has_unrecovered_failure = true
      break
    }
  }
  if to_ascii_lower(traj.overall_status) == "success" &&
    (traj.unresolved_items.length() > 0 || has_unrecovered_failure) {
    findings.push({
      rule_id: "R05-STATUS-CONFLICT",
      severity: P1Warning,
      trajectory_id: traj.id,
      location: "overall_status",
      message: "Trajectory marked 'success' despite unresolved items or unrecovered failed/partial calls",
    })
  }

  // R07: Minimum unique source domain diversity check
  if config.min_unique_domains > 0 &&
    traj_domains.length() < config.min_unique_domains {
    findings.push({
      rule_id: "R07-LOW-DIVERSITY",
      severity: P1Warning,
      trajectory_id: traj.id,
      location: "domains",
      message: "Trajectory has only " +
      traj_domains.length().to_string() +
      " unique valid domains (minimum required: " +
      config.min_unique_domains.to_string() +
      ")",
    })
  }

  (total_calls, unique_valid_docs, valid_content_bytes)
}

///|
/// Internal audit entry point supporting Phase-2 provenance hints (async calls & parallel groups)
/// while keeping the public `AuditConfig` / `ToolCall` / `Turn` types 100% source-compatible.
fn audit_trajectories_with_options(
  trajectories : Array[Trajectory],
  config : AuditConfig,
  async_calls_by_traj : Map[Int32, Map[String, Bool]],
  parallel_groups_by_traj : Map[Int32, Map[String, String]],
  allow_parallel_calls : Bool,
) -> AuditReport {
  let findings : Array[Finding] = []
  let global_call_ids : Map[String, Bool] = Map([])
  let mut total_calls = 0
  let mut unique_valid_docs = 0
  let mut valid_content_bytes = 0

  // R00: Empty dataset must never pass release gating
  if trajectories.length() == 0 {
    findings.push({
      rule_id: "R00-EMPTY-DATASET",
      severity: P0Critical,
      trajectory_id: "dataset",
      location: "dataset",
      message: "Input dataset contains zero trajectories",
    })
  }

  for ti = 0; ti < trajectories.length(); ti = ti + 1 {
    let traj = trajectories[ti]
    let traj_async : Map[String, Bool] = match async_calls_by_traj.get(ti) {
      Some(m) => m
      None => Map([])
    }
    let traj_pgroups : Map[String, String] = match
      parallel_groups_by_traj.get(ti) {
      Some(m) => m
      None => Map([])
    }
    let (c, d, b) = audit_single_trajectory_base(
      traj,
      config,
      traj_async,
      traj_pgroups,
      allow_parallel_calls,
      fn(cid) {
        if global_call_ids.contains(cid) {
          true
        } else {
          global_call_ids.set(cid, true)
          false
        }
      },
      findings,
    )
    total_calls = total_calls + c
    unique_valid_docs = unique_valid_docs + d
    valid_content_bytes = valid_content_bytes + b
  }

  // Filter out explicitly ignored rule IDs
  let active_findings : Array[Finding] = []
  for i = 0; i < findings.length(); i = i + 1 {
    let f = findings[i]
    let mut ignored = false
    for ii = 0; ii < config.ignored_rules.length(); ii = ii + 1 {
      if config.ignored_rules[ii] == f.rule_id {
        ignored = true
        break
      }
    }
    if !ignored {
      active_findings.push(f)
    }
  }

  let mut p0 = 0
  let mut p1 = 0
  let mut p2 = 0
  for i = 0; i < active_findings.length(); i = i + 1 {
    match active_findings[i].severity {
      P0Critical => p0 = p0 + 1
      P1Warning => p1 = p1 + 1
      P2Info => p2 = p2 + 1
    }
  }
  let raw_score = 100 - p0 * 25 - p1 * 7 - p2 * 2
  let score = if raw_score < 0 { 0 } else { raw_score }
  let verdict = if p0 == 0 && score >= config.min_go_score { Go } else { Hold }

  {
    score,
    verdict,
    p0_count: p0,
    p1_count: p1,
    p2_count: p2,
    total_trajectories: trajectories.length(),
    total_calls,
    unique_valid_docs,
    valid_content_bytes,
    findings: active_findings,
  }
}

///|
/// Run the full trajectlint audit suite on a collection of parsed trajectories.
pub fn audit_trajectories(
  trajectories : Array[Trajectory],
  config~ : AuditConfig = AuditConfig::default(),
) -> AuditReport {
  audit_trajectories_with_options(trajectories, config, Map([]), Map([]), false)
}

///|
/// Convenience entry point: parse JSONL text and audit in one call.
pub fn audit_jsonl(
  jsonl : String,
  config~ : AuditConfig = AuditConfig::default(),
) -> Result[AuditReport, String] {
  match parse_jsonl(jsonl) {
    Ok(trajs) => Ok(audit_trajectories(trajs, config~))
    Err(e) => Err(e)
  }
}
