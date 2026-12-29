///|
/// Helper: validate that a turn role is strictly one of the canonical lowercase roles.
fn is_valid_role(role : String) -> Bool {
  role == "user" || role == "assistant" || role == "system" || role == "tool"
}

///|
/// Run the full trajectlint audit suite on a collection of parsed trajectories.
pub fn audit_trajectories(
  trajectories : Array[Trajectory],
  config~ : AuditConfig = AuditConfig::default(),
) -> AuditReport {
  let findings : Array[Finding] = []
  let global_call_ids : Map[String, String] = Map([])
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
    let traj_call_ids : Map[String, Bool] = Map([])
    let seen_content_hashes : Map[String, String] = Map([])
    let traj_domains : Map[String, Bool] = Map([])
    let response_deltas : Array[Int64] = []
    let mut last_user_ms : Int64? = None
    let mut prev_turn_ms : Int64? = None
    let mut has_failed_or_partial = false
    let mut valid_user_turns = 0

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

    for k = 0; k < traj.turns.length(); k = k + 1 {
      let turn = traj.turns[k]
      let loc = "turn[" + turn.turn_index.to_string() + "](" + turn.role + ")"

      // R00: Strict canonical lowercase role check (rejects "User", "Assistant", "bot", etc.)
      if !is_valid_role(turn.role) {
        findings.push({
          rule_id: "R00-INVALID-ROLE",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: loc,
          message: "Non-canonical or unknown role '" +
          turn.role +
          "' (expected lowercase 'user', 'assistant', 'system', or 'tool')",
        })
      }

      // Parse turn timestamp
      let turn_ms : Int64? = match parse_iso8601_ms(turn.timestamp) {
        Ok(ms) => Some(ms)
        Err(e) => {
          findings.push({
            rule_id: "R01-TS-FORMAT",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc,
            message: "Invalid turn timestamp: " + e,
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
              location: loc,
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
              response_deltas.push(a_ms - u_ms)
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
              location: loc,
              message: "Assistant message contains scripted turn-padding / coaching phrase: '" +
              coached[ci] +
              "'",
            })
          }
        }
      }

      // Scan turn content for PII / secret / path leaks (never echo raw sensitive values)
      let turn_ips = find_ipv4_leaks(turn.content)
      for pi = 0; pi < turn_ips.length(); pi = pi + 1 {
        findings.push({
          rule_id: "R06-PII-IP",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: loc,
          message: "Potential unredacted IPv4 leak detected in message",
        })
      }
      let turn_paths = find_local_path_leaks(turn.content)
      for pi = 0; pi < turn_paths.length(); pi = pi + 1 {
        findings.push({
          rule_id: "R06-PII-PATH",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: loc,
          message: "Local filesystem path leak detected in message",
        })
      }
      let turn_secrets = find_secret_leaks(turn.content)
      for pi = 0; pi < turn_secrets.length(); pi = pi + 1 {
        findings.push({
          rule_id: "R06-SECRET",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: loc,
          message: "Potential API key / token leak detected in message",
        })
      }
      let turn_emails = find_email_leaks(turn.content)
      for pi = 0; pi < turn_emails.length(); pi = pi + 1 {
        findings.push({
          rule_id: "R06-PII-EMAIL",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: loc,
          message: "Potential private email leak detected in message",
        })
      }

      // R00: Tool calls require a preceding valid user timestamp anchor
      if turn.tool_calls.length() > 0 && last_user_ms is None {
        findings.push({
          rule_id: "R00-MISSING-USER-ANCHOR",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: loc,
          message: "Tool calls present without any preceding valid 'user' turn timestamp anchor",
        })
      }

      // Audit each tool call in this turn
      let mut prev_call_end : Int64? = None
      for ci = 0; ci < turn.tool_calls.length(); ci = ci + 1 {
        let tc = turn.tool_calls[ci]
        total_calls = total_calls + 1
        let cloc = loc + ".call[" + tc.call_id + "]"

        // R02: Global unique call_id
        match global_call_ids.get(tc.call_id) {
          Some(existing_traj) =>
            findings.push({
              rule_id: "R02-DUP-CALL-ID",
              severity: P0Critical,
              trajectory_id: traj.id,
              location: cloc,
              message: "Duplicate call_id '" +
              tc.call_id +
              "' already used in trajectory '" +
              existing_traj +
              "'",
            })
          None => global_call_ids.set(tc.call_id, traj.id)
        }
        traj_call_ids.set(tc.call_id, true)

        // R01: Causal timestamps for tool calls
        let start_res = parse_iso8601_ms(tc.started_at)
        let end_res = parse_iso8601_ms(tc.finished_at)
        match (start_res, end_res) {
          (Ok(s_ms), Ok(e_ms)) => {
            if e_ms < s_ms {
              findings.push({
                rule_id: "R01-CALL-INVERTED",
                severity: P0Critical,
                trajectory_id: traj.id,
                location: cloc,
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
                    location: cloc,
                    message: "Causal violation: tool started_at precedes user prompt timestamp",
                  })
                }
              None => ()
            }
            match turn_ms {
              Some(a_ms) =>
                if e_ms > a_ms {
                  findings.push({
                    rule_id: "R01-AFTER-ASSISTANT",
                    severity: P0Critical,
                    trajectory_id: traj.id,
                    location: cloc,
                    message: "Causal violation: tool finished_at is later than assistant response timestamp",
                  })
                }
              None => ()
            }
            match prev_call_end {
              Some(pe) =>
                if s_ms < pe {
                  findings.push({
                    rule_id: "R01-CALL-OVERLAP",
                    severity: P1Warning,
                    trajectory_id: traj.id,
                    location: cloc,
                    message: "Sequential tool calls overlap in timestamps within the same turn",
                  })
                }
              None => ()
            }
            prev_call_end = Some(e_ms)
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

        // R04 & R05: Content quality, byte count, dedup, and failure evidence
        match tc.status {
          Success => {
            let actual_bytes = utf8_byte_len(tc.content)
            let mut is_valid_doc = true
            if tc.reported_bytes != actual_bytes {
              findings.push({
                rule_id: "R04-BYTE-MISMATCH",
                severity: P1Warning,
                trajectory_id: traj.id,
                location: cloc,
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
                location: cloc,
                message: "Success call has suspiciously small body (" +
                actual_bytes.to_string() +
                " B); likely SPA shell or empty page",
              })
            }
            if has_truncation_marker(tc.content) {
              is_valid_doc = false
              findings.push({
                rule_id: "R04-TRUNCATED",
                severity: P0Critical,
                trajectory_id: traj.id,
                location: cloc,
                message: "Extracted document contains hard truncation marker",
              })
            }
            if has_nav_chrome_pollution(tc.content) {
              findings.push({
                rule_id: "R04-NAV-CHROME",
                severity: P1Warning,
                trajectory_id: traj.id,
                location: cloc,
                message: "Extracted body starts with navigation chrome (e.g. Skip to main content)",
              })
            }
            if is_spa_or_challenge_shell(tc.content) {
              is_valid_doc = false
              findings.push({
                rule_id: "R04-SPA-SHELL",
                severity: P1Warning,
                trajectory_id: traj.id,
                location: cloc,
                message: "JS challenge or SPA shell mislabeled as 'success' instead of 'partial'",
              })
            }
            // Only genuinely valid, non-truncated, non-SPA bodies count toward valid docs
            if is_valid_doc {
              let fp = content_fingerprint(tc.content)
              match seen_content_hashes.get(fp) {
                Some(orig_id) =>
                  findings.push({
                    rule_id: "R04-DUP-CONTENT",
                    severity: P1Warning,
                    trajectory_id: traj.id,
                    location: cloc,
                    message: "Duplicate document body identical to earlier call '" +
                    orig_id +
                    "' (fingerprint " +
                    fp +
                    ")",
                  })
                None => {
                  seen_content_hashes.set(fp, tc.call_id)
                  unique_valid_docs = unique_valid_docs + 1
                  valid_content_bytes = valid_content_bytes + actual_bytes
                  let host = extract_host(tc.url)
                  if host != "" {
                    traj_domains.set(host, true)
                  }
                }
              }
            }
          }
          Partial => has_failed_or_partial = true
          Failed => {
            has_failed_or_partial = true
            if tc.error_snippet.trim().to_owned() == "" {
              findings.push({
                rule_id: "R05-EMPTY-ERR-SNIPPET",
                severity: P1Warning,
                trajectory_id: traj.id,
                location: cloc,
                message: "Failed call (HTTP " +
                tc.http_status.to_string() +
                ") has empty error_snippet; preserve sanitized error evidence",
              })
            }
          }
        }

        // R06: Comprehensive PII/secret scan across url, error_snippet, and content (never echo raw values)
        let url_secrets = find_secret_leaks(tc.url)
        for pi = 0; pi < url_secrets.length(); pi = pi + 1 {
          findings.push({
            rule_id: "R06-URL-SECRET",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc + ".call[" + (ci + 1).to_string() + "].url",
            message: "Secret leaked in tool URL query/path",
          })
        }
        let err_ips = find_ipv4_leaks(tc.error_snippet)
        for pi = 0; pi < err_ips.length(); pi = pi + 1 {
          findings.push({
            rule_id: "R06-PII-ERR-IP",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc + ".call[" + (ci + 1).to_string() + "].error_snippet",
            message: "Unredacted IPv4 leaked in error_snippet",
          })
        }
        let err_paths = find_local_path_leaks(tc.error_snippet)
        for pi = 0; pi < err_paths.length(); pi = pi + 1 {
          findings.push({
            rule_id: "R06-PII-ERR-PATH",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc + ".call[" + (ci + 1).to_string() + "].error_snippet",
            message: "Local path leaked in error_snippet",
          })
        }
        let err_secrets = find_secret_leaks(tc.error_snippet)
        for pi = 0; pi < err_secrets.length(); pi = pi + 1 {
          findings.push({
            rule_id: "R06-ERR-SECRET",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc + ".call[" + (ci + 1).to_string() + "].error_snippet",
            message: "Secret leaked in error_snippet",
          })
        }
        let body_paths = find_local_path_leaks(tc.content)
        for pi = 0; pi < body_paths.length(); pi = pi + 1 {
          findings.push({
            rule_id: "R06-PII-BODY-PATH",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc + ".call[" + (ci + 1).to_string() + "].content",
            message: "Local path leaked in tool output",
          })
        }
        let body_secrets = find_secret_leaks(tc.content)
        for pi = 0; pi < body_secrets.length(); pi = pi + 1 {
          findings.push({
            rule_id: "R06-BODY-SECRET",
            severity: P0Critical,
            trajectory_id: traj.id,
            location: loc + ".call[" + (ci + 1).to_string() + "].content",
            message: "Secret token leaked in tool output",
          })
        }
      }
    }

    // R00: Every trajectory must contain at least one substantive 'user' turn
    if traj.turns.length() > 0 && valid_user_turns == 0 {
      findings.push({
        rule_id: "R00-NO-USER-TURN",
        severity: P0Critical,
        trajectory_id: traj.id,
        location: "turns",
        message: "Trajectory contains zero substantive 'user' turns",
      })
    }

    // R02: Check orphan provenance call_id references
    for ri = 0; ri < traj.referenced_call_ids.length(); ri = ri + 1 {
      let ref_id = traj.referenced_call_ids[ri]
      if !traj_call_ids.contains(ref_id) {
        findings.push({
          rule_id: "R02-ORPHAN-REF",
          severity: P0Critical,
          trajectory_id: traj.id,
          location: "referenced_call_ids",
          message: "Provenance references non-existent call_id '" + ref_id + "'",
        })
      }
    }

    // R03: Detect mechanical constant response intervals (synthetic script artifact)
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

    // R05: Task-level overall_status consistency
    if has_failed_or_partial &&
      to_ascii_lower(traj.overall_status) == "success" &&
      traj.unresolved_items.length() > 0 {
      findings.push({
        rule_id: "R05-STATUS-CONFLICT",
        severity: P1Warning,
        trajectory_id: traj.id,
        location: "overall_status",
        message: "Trajectory lists unresolved_items but overall_status is still 'success' (should be 'partial')",
      })
    }

    // R07: Minimum unique source domain diversity check (when configured > 0)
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

  // Score calculation: start at 100, -25 per P0, -7 per P1, -2 per P2, floor 0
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
