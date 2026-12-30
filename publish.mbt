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
fn is_exact_nonneg_int32_token(
  s : String,
  start : Int32,
  end_pos : Int32,
) -> Bool {
  if start >= end_pos {
    return false
  }
  let mut p = start
  // Reject leading '-' (including '-1' and '-0')
  if s.code_unit_at(p).to_int() == 45 {
    return false
  }
  // Integer part (RFC 8259: '0' or [1-9][0-9]*)
  let int_start = p
  let first = s.code_unit_at(p).to_int()
  if first == 48 {
    p = p + 1
  } else if first >= 49 && first <= 57 {
    p = p + 1
    while p < end_pos {
      let c = s.code_unit_at(p).to_int()
      if c >= 48 && c <= 57 {
        p = p + 1
      } else {
        break
      }
    }
  } else {
    return false
  }
  let int_end = p
  // Optional fractional part
  let mut frac_start = p
  let mut frac_end = p
  if p < end_pos && s.code_unit_at(p).to_int() == 46 {
    p = p + 1
    frac_start = p
    while p < end_pos {
      let c = s.code_unit_at(p).to_int()
      if c >= 48 && c <= 57 {
        p = p + 1
      } else {
        break
      }
    }
    frac_end = p
    if frac_end == frac_start {
      return false
    }
  }
  // Optional exponent part
  let mut exp_val : Int64 = 0L
  if p < end_pos {
    let ec = s.code_unit_at(p).to_int()
    if ec == 101 || ec == 69 {
      p = p + 1
      let mut exp_neg = false
      if p < end_pos {
        let sc = s.code_unit_at(p).to_int()
        if sc == 45 {
          exp_neg = true
          p = p + 1
        } else if sc == 43 {
          p = p + 1
        }
      }
      let exp_start = p
      while p < end_pos {
        let c = s.code_unit_at(p).to_int()
        if c >= 48 && c <= 57 {
          let d = (c - 48).to_int64()
          if exp_val < 2_000_000_000L {
            exp_val = exp_val * 10L + d
          }
          p = p + 1
        } else {
          break
        }
      }
      if p == exp_start {
        return false
      }
      if exp_neg {
        exp_val = -exp_val
      }
    }
  }
  if p != end_pos {
    return false
  }
  // Scan significant digits across int_digits ++ frac_digits with zero float loss
  let int_len = int_end - int_start
  let frac_len = frac_end - frac_start
  let total_digits = int_len + frac_len
  let mut first_nz = -1
  let mut last_nz = -1
  for idx = 0; idx < total_digits; idx = idx + 1 {
    let cu = if idx < int_len {
      s.code_unit_at(int_start + idx).to_int()
    } else {
      s.code_unit_at(frac_start + (idx - int_len)).to_int()
    }
    if cu != 48 {
      if first_nz < 0 {
        first_nz = idx
      }
      last_nz = idx
    }
  }
  // Mathematically zero (0, 0.0, 0e100, etc.) -> valid non-negative Int32
  if first_nz < 0 {
    return true
  }
  let trailing_zeros = total_digits - 1 - last_nz
  let net_exp = exp_val - frac_len.to_int64() + trailing_zeros.to_int64()
  // Any negative net exponent means nonzero fractional digit (rejects 1.00000000000000001, 1.5, etc.)
  if net_exp < 0L {
    return false
  }
  let sig_len = (last_nz - first_nz + 1).to_int64()
  if sig_len + net_exp > 10L {
    return false
  }
  let mut val : Int64 = 0L
  for idx = first_nz; idx <= last_nz; idx = idx + 1 {
    let cu = if idx < int_len {
      s.code_unit_at(int_start + idx).to_int()
    } else {
      s.code_unit_at(frac_start + (idx - int_len)).to_int()
    }
    val = val * 10L + (cu - 48).to_int64()
  }
  let mut k : Int64 = 0L
  while k < net_exp {
    val = val * 10L
    k = k + 1L
  }
  val >= 0L && val <= 2147483647L
}

///|
fn is_json_delim(cu : Int32) -> Bool {
  cu == 32 ||
  cu == 9 ||
  cu == 10 ||
  cu == 13 ||
  cu == 44 ||
  cu == 125 ||
  cu == 93
}

///|
/// Single-pass raw JSON structural scan enforcing:
/// 1. NO duplicate decoded JSON keys within any object (incl. `\uXXXX` escapes)
/// 2. Exact lexical non-negative Int32 tokens for `turn_index`, `http_status`,
///    `reported_bytes`, `extracted_text_bytes` BEFORE float parsing.
/// Guarantees zero raw key/value echo in `Err(...)` messages.
fn check_raw_publishable_json_contract(raw : String) -> Result[Unit, String] {
  let n = raw.length()
  let stack : Array[ObjKeySet?] = []
  let mut i = 0
  while i < n {
    let cu = raw.code_unit_at(i).to_int()
    if cu == 34 {
      let (end_q, has_esc) = scan_json_str_bounds(raw, i)
      if end_q < 0 {
        return Err("publishable validation error: unterminated JSON string")
      }
      let after_ws = skip_ws_cu(raw, end_q + 1)
      if after_ws < n && raw.code_unit_at(after_ws).to_int() == 58 {
        let key = decode_json_str_span(raw, i, end_q, has_esc)
        if stack.length() > 0 {
          match stack[stack.length() - 1] {
            Some(seen) =>
              if seen.insert(key) {
                return Err(
                  "publishable validation error: duplicate JSON key in object",
                )
              }
            None => ()
          }
        }
        let val_start = skip_ws_cu(raw, after_ws + 1)
        if is_int_key(key) {
          let mut val_end = val_start
          while val_end < n &&
                !is_json_delim(raw.code_unit_at(val_end).to_int()) {
            val_end = val_end + 1
          }
          if !is_exact_nonneg_int32_token(raw, val_start, val_end) {
            return Err(
              "publishable validation error: invalid integer in " + key,
            )
          }
          i = val_end
          continue
        }
        i = after_ws + 1
        continue
      }
      i = end_q + 1
      continue
    } else if cu == 123 {
      stack.push(Some(ObjKeySet::new()))
    } else if cu == 91 {
      stack.push(None)
    } else if cu == 125 || cu == 93 {
      if stack.length() > 0 {
        let _ = stack.pop()
      }
    }
    i = i + 1
  }
  Ok(())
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
  if !is_clean_identifier(value) {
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
  match (m.get("id"), m.get("trajectory_id")) {
    (Some(String(a)), Some(String(b))) =>
      if a != b {
        return Err(
          "publishable validation error: conflicting id and trajectory_id in root",
        )
      }
    _ => ()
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
    let role_lower = match tm.get("role") {
      Some(String(r)) => to_ascii_lower(r)
      _ => ""
    }
    let is_assistant = role_lower == "assistant"
    match tm.get("citations") {
      Some(Array(carr)) => {
        if !is_assistant && carr.length() > 0 {
          return Err(
            "publishable validation error: non-assistant turn contains citations in " +
            tpath,
          )
        }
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
      }
      _ => ()
    }
    match tm.get("cited_call_ids") {
      Some(Array(ids)) => {
        if !is_assistant && ids.length() > 0 {
          return Err(
            "publishable validation error: non-assistant turn contains cited_call_ids in " +
            tpath,
          )
        }
        match
          validate_string_id_array(
            ids,
            tpath + ".cited_call_ids",
            clean_id_cache,
          ) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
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
              match (km.get("reported_bytes"), km.get("extracted_text_bytes")) {
                (Some(Number(rb, ..)), Some(Number(eb, ..))) =>
                  if rb != eb {
                    return Err(
                      "publishable validation error: conflicting reported_bytes and extracted_text_bytes in " +
                      kpath,
                    )
                  }
                _ => ()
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
  match check_raw_publishable_json_contract(clean_input) {
    Ok(_) => ()
    Err(e) => return Err(e)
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
  parse_provenance_from_json_obj(m)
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

///|
test "audit_publishable_jsonl enforces exact lexical integers, alias consistency, and assistant-only citations" {
  let clean = "{\"id\":\"t_clean\",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[\"call_1\"],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"q\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:04Z\",\"content\":\"a1\",\"citations\":[{\"claim_id\":\"c1\",\"call_ids\":[\"call_1\"],\"role\":\"supporting\"}],\"tool_calls\":[{\"call_id\":\"call_1\",\"tool_name\":\"http_fetch\",\"url\":\"https://docs.invalid/a\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:03Z\",\"http_status\":200,\"content\":\"Clean synthetic body text exceeding sixty-four UTF-8 bytes without secrets.\"}]}]}"
  // Accepted mathematically exact integers: 1, 1.0, 1e0 -> GO;
  // 0, 1.50e1, 2147483647 -> accepted by lexical int32 contract (Ok, not Err; R00 handles turn_index domain rules)
  for tok in ["1", "1.0", "1e0"] {
    let s = clean.replace(old="\"turn_index\":1", new="\"turn_index\":" + tok)
    match audit_publishable_jsonl(s) {
      Ok(r) =>
        if !(r.verdict is Go) {
          fail("tok=" + tok + " verdict!=Go: " + render_provenance_json(r))
        }
      Err(e) => fail("tok=" + tok + " Err: " + e)
    }
  }
  for tok in ["0", "1.50e1", "2147483647"] {
    let s = clean.replace(old="\"turn_index\":1", new="\"turn_index\":" + tok)
    assert_true(audit_publishable_jsonl(s) is Ok(_))
  }
  // Equal aliases allowed
  let eq_id = clean.replace(
    old="\"id\":\"t_clean\"",
    new="\"id\":\"t_clean\",\"trajectory_id\":\"t_clean\"",
  )
  assert_true(
    match audit_publishable_jsonl(eq_id) {
      Ok(r) => r.verdict is Go
      Err(_) => false
    },
  )
  let eq_bytes = clean.replace(
    old="\"http_status\":200",
    new="\"http_status\":200,\"reported_bytes\":71,\"extracted_text_bytes\":71",
  )
  assert_true(
    match audit_publishable_jsonl(eq_bytes) {
      Ok(r) => r.verdict is Go
      Err(_) => false
    },
  )
  // Empty citations array on user turn allowed
  let empty_user_cit = clean.replace(
    old="\"content\":\"q\"",
    new="\"content\":\"q\",\"citations\":[]",
  )
  assert_true(
    match audit_publishable_jsonl(empty_user_cit) {
      Ok(r) => r.verdict is Go
      Err(_) => false
    },
  )
  // Rejected exact-lexical non-integers & out-of-range tokens
  for
    bad_tok in [
      "1.00000000000000001", "1.5", "-1", "-0", "2147483648", "1e20", "1e-1",
    ] {
    let s = clean.replace(
      old="\"turn_index\":1",
      new="\"turn_index\":" + bad_tok,
    )
    assert_true(audit_publishable_jsonl(s) is Err(_))
  }
  // Conflicting id vs trajectory_id -> Err
  assert_true(
    audit_publishable_jsonl(
      clean.replace(
        old="\"id\":\"t_clean\"",
        new="\"id\":\"t_clean\",\"trajectory_id\":\"other\"",
      ),
    )
    is Err(_),
  )
  // Conflicting reported_bytes vs extracted_text_bytes -> Err
  assert_true(
    audit_publishable_jsonl(
      clean.replace(
        old="\"http_status\":200",
        new="\"http_status\":200,\"reported_bytes\":71,\"extracted_text_bytes\":1",
      ),
    )
    is Err(_),
  )
  // Non-assistant turn with non-empty citations or cited_call_ids -> Err
  assert_true(
    audit_publishable_jsonl(
      clean.replace(
        old="\"content\":\"q\"",
        new="\"content\":\"q\",\"citations\":[{\"claim_id\":\"u\",\"call_ids\":[\"call_1\"],\"role\":\"supporting\"}]",
      ),
    )
    is Err(_),
  )
  assert_true(
    audit_publishable_jsonl(
      clean.replace(
        old="\"content\":\"q\"",
        new="\"content\":\"q\",\"cited_call_ids\":[\"call_1\"]",
      ),
    )
    is Err(_),
  )
}
