///|
/// Pure MoonBit strict publishable validation & audit API (`v0.2.0`).
/// Brings native MoonBit library consumers to 1:1 parity with `cli.mjs` and `audit_unified.mjs`:
/// - Enforces strict field allowlists (root, turn, tool_call, citation)
/// - Enforces JSON types, non-negative Int32 bounds (`0..2147483647`, integer only)
/// - Enforces mutual exclusion of `content` and `extracted_full_text`
/// - Rejects ALL duplicate decoded JSON keys within the same object (incl. `\uXXXX` escapes)
/// - Enforces privacy cleanliness (`redact_sensitive(v) == v && !has_uncertain_redaction(v)`)
///   on ALL identifier, enum, timestamp, and citation reference fields (with bounded memo cache)
/// - Guarantees ZERO raw key/value echo in error messages (1-based structural field paths only)
///
/// Existing low-level APIs (`audit_jsonl`, `audit_provenance_jsonl`, `ProvenanceStreamSession::new`,
/// `B2TwoPassSession::new`) remain backwards-compatible for internal/research callers, but do NOT
/// reject unknown extension fields or dirty identifiers.

///|
fn is_allowed_root_key(k : String) -> Bool {
  k == "id" ||
  k == "trajectory_id" ||
  k == "overall_status" ||
  k == "unresolved_items" ||
  k == "referenced_call_ids" ||
  k == "turns"
}

///|
fn is_allowed_turn_key(k : String) -> Bool {
  k == "turn_index" ||
  k == "role" ||
  k == "timestamp" ||
  k == "content" ||
  k == "tool_calls" ||
  k == "citations" ||
  k == "cited_call_ids"
}

///|
fn is_allowed_call_key(k : String) -> Bool {
  k == "call_id" ||
  k == "tool_name" ||
  k == "url" ||
  k == "status" ||
  k == "started_at" ||
  k == "finished_at" ||
  k == "http_status" ||
  k == "content" ||
  k == "error_snippet" ||
  k == "extracted_full_text" ||
  k == "reported_bytes" ||
  k == "extracted_text_bytes" ||
  k == "execution_mode" ||
  k == "delivered_at" ||
  k == "retry_of" ||
  k == "parallel_group"
}

///|
fn is_allowed_cit_key(k : String) -> Bool {
  k == "claim_id" || k == "call_ids" || k == "role"
}

///|
fn is_array_key(k : String) -> Bool {
  k == "turns" ||
  k == "tool_calls" ||
  k == "unresolved_items" ||
  k == "referenced_call_ids" ||
  k == "citations" ||
  k == "cited_call_ids"
}

///|
fn is_int_key(k : String) -> Bool {
  k == "turn_index" ||
  k == "http_status" ||
  k == "reported_bytes" ||
  k == "extracted_text_bytes"
}

///|
fn is_raw_text_key(k : String) -> Bool {
  k == "content" ||
  k == "error_snippet" ||
  k == "extracted_full_text" ||
  k == "url"
}

///|
fn is_nonneg_int32_json(v : Json) -> Bool {
  match v {
    Number(num, ..) => {
      if num < 0.0 || num > 2147483647.0 {
        return false
      }
      num.floor() == num
    }
    _ => false
  }
}

///|
fn check_clean_id(
  value : String,
  path : String,
  cache : Map[String, Bool],
) -> Result[Unit, String] {
  if cache.contains(value) {
    return Ok(())
  }
  if redact_sensitive(value) != value || has_uncertain_redaction(value) {
    return Err("publishable validation error: sensitive value in " + path)
  }
  if cache.length() < 4096 {
    cache.set(value, true)
  }
  Ok(())
}

///|
fn validate_string_id_array(
  arr : Array[Json],
  path : String,
  cache : Map[String, Bool],
) -> Result[Unit, String] {
  for i = 0; i < arr.length(); i = i + 1 {
    match arr[i] {
      String(s) =>
        match check_clean_id(s, path + "[" + (i + 1).to_string() + "]", cache) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
      _ =>
        return Err(
          "publishable validation error: expected string in " +
          path +
          "[" +
          (i + 1).to_string() +
          "]",
        )
    }
  }
  Ok(())
}

///|
fn validate_cit_obj_publishable(
  cm : Map[String, Json],
  path : String,
  cache : Map[String, Bool],
) -> Result[Unit, String] {
  for kv in cm.iter() {
    let k = kv.0
    if !is_allowed_cit_key(k) {
      return Err("publishable validation error: unknown field in " + path)
    }
  }
  match cm.get("claim_id") {
    Some(String(s)) =>
      match check_clean_id(s, path + ".claim_id", cache) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    Some(_) =>
      return Err(
        "publishable validation error: expected string in " + path + ".claim_id",
      )
    None => ()
  }
  match cm.get("call_ids") {
    Some(Array(ids)) =>
      match validate_string_id_array(ids, path + ".call_ids", cache) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    _ =>
      return Err(
        "publishable validation error: expected array in " + path + ".call_ids",
      )
  }
  match cm.get("role") {
    Some(String(r)) => {
      let low = to_ascii_lower(r)
      if low != "supporting" && low != "negative_evidence" {
        return Err(
          "publishable validation error: invalid role enum in " + path + ".role",
        )
      }
    }
    Some(_) =>
      return Err(
        "publishable validation error: expected string in " + path + ".role",
      )
    None => ()
  }
  Ok(())
}

///|
fn validate_fields_obj_publishable(
  obj : Map[String, Json],
  scope : Int32, // 0 = root, 1 = turn, 2 = call
  path : String,
  cache : Map[String, Bool],
) -> Result[Unit, String] {
  for kv in obj.iter() {
    let k = kv.0
    let v = kv.1
    let allowed = if scope == 0 {
      is_allowed_root_key(k)
    } else if scope == 1 {
      is_allowed_turn_key(k)
    } else {
      is_allowed_call_key(k)
    }
    if !allowed {
      return Err("publishable validation error: unknown field in " + path)
    }
    if is_array_key(k) {
      match v {
        Array(_) => ()
        _ =>
          return Err(
            "publishable validation error: expected array in " + path + "." + k,
          )
      }
    } else if is_int_key(k) {
      if !is_nonneg_int32_json(v) {
        return Err(
          "publishable validation error: invalid integer in " + path + "." + k,
        )
      }
    } else {
      match v {
        String(s) =>
          if !is_raw_text_key(k) {
            match check_clean_id(s, path + "." + k, cache) {
              Ok(_) => ()
              Err(e) => return Err(e)
            }
          }
        _ =>
          return Err(
            "publishable validation error: expected string in " + path + "." + k,
          )
      }
    }
  }
  Ok(())
}

///|
/// Validate a parsed trajectory root JSON object against the strict publishable contract.
/// Guarantees zero raw key/value echo in `Err(...)` messages.
pub fn validate_publishable_json_obj(
  m : Map[String, Json],
  clean_id_cache~ : Map[String, Bool] = Map([]),
) -> Result[Unit, String] {
  match validate_fields_obj_publishable(m, 0, "root", clean_id_cache) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  match m.get("referenced_call_ids") {
    Some(Array(arr)) =>
      match
        validate_string_id_array(arr, "referenced_call_ids", clean_id_cache) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    _ => ()
  }
  match m.get("unresolved_items") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          String(_) => ()
          _ =>
            return Err(
              "publishable validation error: expected string in unresolved_items[" +
              (i + 1).to_string() +
              "]",
            )
        }
      }
    _ => ()
  }
  let turns = match m.get("turns") {
    Some(Array(arr)) => arr
    _ => return Err("publishable validation error: missing turns array in root")
  }
  for ti = 0; ti < turns.length(); ti = ti + 1 {
    let tpath = "turn[" + (ti + 1).to_string() + "]"
    let tm = match turns[ti] {
      Object(obj) => obj
      _ =>
        return Err("publishable validation error: expected object in " + tpath)
    }
    match validate_fields_obj_publishable(tm, 1, tpath, clean_id_cache) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    match tm.get("citations") {
      Some(Array(carr)) =>
        for ci = 0; ci < carr.length(); ci = ci + 1 {
          let cpath = tpath + ".citations[" + (ci + 1).to_string() + "]"
          match carr[ci] {
            Object(cm) =>
              match validate_cit_obj_publishable(cm, cpath, clean_id_cache) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
            _ =>
              return Err(
                "publishable validation error: expected object in " + cpath,
              )
          }
        }
      _ => ()
    }
    match tm.get("cited_call_ids") {
      Some(Array(ids)) =>
        match
          validate_string_id_array(
            ids,
            tpath + ".cited_call_ids",
            clean_id_cache,
          ) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
      _ => ()
    }
    match tm.get("tool_calls") {
      Some(Array(tcs)) =>
        for ki = 0; ki < tcs.length(); ki = ki + 1 {
          let kpath = tpath + ".call[" + (ki + 1).to_string() + "]"
          match tcs[ki] {
            Object(km) => {
              match
                validate_fields_obj_publishable(km, 2, kpath, clean_id_cache) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
              if km.contains("content") && km.contains("extracted_full_text") {
                return Err(
                  "publishable validation error: conflicting content fields in " +
                  kpath,
                )
              }
            }
            _ =>
              return Err(
                "publishable validation error: expected object in " + kpath,
              )
          }
        }
      _ => ()
    }
  }
  Ok(())
}

///|
/// Parse and strictly validate a single publishable trajectory JSON line.
/// Runs BOM strip + all-key duplicate check + `@json.parse` + strict allowlist &
/// clean-ID validation + provenance metadata parsing.
pub fn parse_publishable_trajectory_json(
  input : String,
  clean_id_cache~ : Map[String, Bool] = Map([]),
) -> Result[ProvenanceTrajectory, String] {
  let clean_input = strip_bom(input)
  match check_no_duplicate_json_keys(clean_input) {
    Ok(_) => ()
    Err(_) =>
      return Err("publishable validation error: duplicate JSON key in object")
  }
  let parsed = @json.parse(clean_input) catch {
    _ => return Err("publishable validation error: invalid JSON syntax")
  }
  let m = match parsed {
    Object(obj) => obj
    _ => return Err("publishable validation error: root must be a JSON object")
  }
  match validate_publishable_json_obj(m, clean_id_cache~) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  parse_provenance_trajectory_json(clean_input)
}

///|
/// Strict publishable full-batch JSONL audit (recommended default for MoonBit library consumers).
/// Enforces exact parity with `cli.mjs --provenance-strict` and `audit_unified.mjs --format trajectlint`:
/// - Rejects unknown fields, dirty identifiers, conflicting fields, bad types, duplicate JSON keys (`Err`)
/// - Blocks text privacy hits, uncertain boundaries, causal/provenance violations (`Ok(Hold)`)
/// - Never echoes raw sentinel values in errors or reports.
pub fn audit_publishable_jsonl(
  jsonl : String,
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
) -> Result[ProvenanceAuditReport, String] {
  let clean_jsonl = strip_bom(jsonl)
  let cache : Map[String, Bool] = Map([])
  let pts : Array[ProvenanceTrajectory] = []
  let mut line_no = 0
  for line in clean_jsonl.split("\n") {
    line_no = line_no + 1
    let trimmed = line.trim().to_owned()
    if trimmed == "" {
      continue
    }
    match parse_publishable_trajectory_json(trimmed, clean_id_cache=cache) {
      Ok(pt) => pts.push(pt)
      Err(e) => return Err("line " + line_no.to_string() + ": " + e)
    }
  }
  let strict_cfg = { ..config, strict_provenance: true, }
  Ok(audit_provenance_trajectories(pts, config=strict_cfg))
}

///|
test "audit_publishable_jsonl enforces CLI-parity allowlists, clean IDs, and zero raw echo" {
  let clean = "{\"id\":\"t_clean\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"call_1\",\"call_2\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:04Z\",\"content\":\"a1\",\"citations\":[{\"claim_id\":\"c1\",\"call_ids\":[\"call_1\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"call_1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/a\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"http_status\":200,\"content\":\"Clean synthetic body text exceeding sixty-four UTF-8 bytes without secrets.\"}]},{\"turn_index\":3,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:10Z\",\"content\":\"q2\"},{\"turn_index\":4,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:15Z\",\"content\":\"a2\",\"citations\":[{\"claim_id\":\"c2\",\"call_ids\":[\"call_1\",\"call_2\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"call_2\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/b\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:11Z\",\"finished_at\":\"2026-12-29T10:00:13Z\",\"http_status\":200,\"content\":\"Clean synthetic second body text exceeding sixty-four UTF-8 bytes cleanly.\"}]}]}"
  let ok_r = match audit_publishable_jsonl(clean) {
    Ok(r) => r
    Err(e) => fail("clean failed: " + e)
  }
  assert_true(ok_r.verdict is Go)

  let m = "marker@trace.invalid"
  // Body email -> Ok(Hold), zero echo
  let body_email = clean.replace(
    old="\"content\":\"q\"",
    new="\"content\":\"" + m + "\"",
  )
  let hold_r = match audit_publishable_jsonl(body_email) {
    Ok(r) => r
    Err(e) => fail("body email must HOLD not Err: " + e)
  }
  assert_true(hold_r.verdict is Hold)
  assert_false(render_provenance_json(hold_r).contains(m))

  // Future evidence -> Ok(Hold)
  let fut = clean.replace(
    old="\"call_ids\":[\"call_1\"]",
    new="\"call_ids\":[\"call_2\"]",
  )
  assert_true(
    match audit_publishable_jsonl(fut) {
      Ok(r) => r.verdict is Hold
      Err(_) => false
    },
  )

  // Dirty identifiers, unknown fields, duplicate keys -> Err with ZERO raw echo
  let err_cases = [
    clean.replace(old="\"id\":\"t_clean\"", new="\"id\":\"" + m + "\""),
    clean.replace(
      old="\"tool_name\":\"http_fetch\"",
      new="\"tool_name\":\"" + m + "\"",
    ),
    clean.replace_all(old="call_1", new=m),
    clean.replace(old="\"claim_id\":\"c1\"", new="\"claim_id\":\"" + m + "\""),
    clean.replace(
      old="\"overall_status\":\"success\"",
      new="\"extra\":\"" + m + "\",\"overall_status\":\"success\"",
    ),
    clean.replace(
      old="\"role\":\"user\"",
      new="\"extra_turn\":1,\"role\":\"user\"",
    ),
    clean.replace(
      old="\"call_ids\":[\"call_1\"]",
      new="\"call_ids\":[\"call_2\"],\"call_ids\":[\"call_1\"]",
    ),
  ]
  for i = 0; i < err_cases.length(); i = i + 1 {
    match audit_publishable_jsonl(err_cases[i]) {
      Ok(_) => fail("case " + i.to_string() + " must return Err")
      Err(e) => assert_false(e.contains(m))
    }
  }
}
