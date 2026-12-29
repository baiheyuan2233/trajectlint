///|
/// Helper: extract a String field from a JSON object with a default fallback.
fn get_str(obj : Map[String, Json], key : String, default : String) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => default
  }
}

///|
/// Helper: extract a strictly required String field (rejects missing or non-string types).
fn require_str(obj : Map[String, Json], key : String) -> Result[String, String] {
  match obj.get(key) {
    Some(String(s)) => Ok(s)
    Some(_) => Err("field '" + key + "' must be a JSON string")
    None => Err("missing required field '" + key + "'")
  }
}

///|
/// Helper: extract an Int field from a JSON object, rejecting non-numeric types if present.
fn get_int_strict(
  obj : Map[String, Json],
  key : String,
  default : Int32,
) -> Result[Int32, String] {
  match obj.get(key) {
    Some(Number(n, ..)) => Ok(n.to_int())
    Some(_) => Err("field '" + key + "' must be a JSON number")
    None => Ok(default)
  }
}

///|
/// Helper: extract an optional String field, rejecting non-string JSON types when present.
fn get_str_strict(
  obj : Map[String, Json],
  key : String,
  default : String,
) -> Result[String, String] {
  match obj.get(key) {
    Some(String(s)) => Ok(s)
    Some(_) => Err("field '" + key + "' must be a JSON string")
    None => Ok(default)
  }
}

///|
/// Helper: extract an optional Array[String] field, rejecting non-array or non-string items.
fn get_str_array_strict(
  obj : Map[String, Json],
  key : String,
) -> Result[Array[String], String] {
  let out : Array[String] = []
  match obj.get(key) {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          String(s) => out.push(s)
          _ => return Err("field '" + key + "' must contain only JSON strings")
        }
      }
    Some(_) => return Err("field '" + key + "' must be a JSON array")
    None => ()
  }
  Ok(out)
}

///|
/// Strictly parse CallStatus string ("success" | "ok" | "partial" | "failed").
fn parse_call_status(s : String) -> Result[CallStatus, String] {
  match to_ascii_lower(s) {
    "success" | "ok" => Ok(Success)
    "partial" => Ok(Partial)
    "failed" | "error" => Ok(Failed)
    _ => Err("unknown tool_call status '" + s + "'")
  }
}

///|
/// Parse a single ToolCall JSON object with strict type validation.
fn parse_tool_call(j : Json) -> Result[ToolCall, String] {
  match j {
    Object(m) => {
      let call_id = match require_str(m, "call_id") {
        Ok(v) =>
          if v.trim().to_owned() == "" {
            return Err("tool_call 'call_id' cannot be empty")
          } else {
            v
          }
        Err(e) => return Err("tool_call " + e)
      }
      let status_str = match get_str_strict(m, "status", "success") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + e)
      }
      let status = match parse_call_status(status_str) {
        Ok(st) => st
        Err(e) => return Err("tool_call: " + e)
      }
      let started_at = match require_str(m, "started_at") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + e)
      }
      let finished_at = match require_str(m, "finished_at") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + e)
      }
      let content = match m.get("content") {
        Some(_) =>
          match get_str_strict(m, "content", "") {
            Ok(v) => v
            Err(e) => return Err("tool_call " + e)
          }
        None =>
          match get_str_strict(m, "extracted_full_text", "") {
            Ok(v) => v
            Err(e) => return Err("tool_call " + e)
          }
      }
      let tool_name = match get_str_strict(m, "tool_name", "http_fetch") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + e)
      }
      let url = match get_str_strict(m, "url", "") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + e)
      }
      let error_snippet = match get_str_strict(m, "error_snippet", "") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + e)
      }
      let http_status = match get_int_strict(m, "http_status", 200) {
        Ok(v) => v
        Err(e) => return Err("tool_call " + e)
      }
      let default_bytes = utf8_byte_len(content)
      let reported_bytes = match m.get("reported_bytes") {
        Some(_) =>
          match get_int_strict(m, "reported_bytes", default_bytes) {
            Ok(v) => v
            Err(e) => return Err("tool_call " + e)
          }
        None =>
          match get_int_strict(m, "extracted_text_bytes", default_bytes) {
            Ok(v) => v
            Err(e) => return Err("tool_call " + e)
          }
      }
      Ok({
        call_id,
        tool_name,
        url,
        status,
        started_at,
        finished_at,
        http_status,
        content,
        error_snippet,
        reported_bytes,
      })
    }
    _ => Err("tool_call must be a JSON object")
  }
}

///|
/// Parse a single Turn JSON object with strict role/timestamp/index validation.
fn parse_turn(j : Json, idx : Int32) -> Result[Turn, String] {
  match j {
    Object(m) => {
      let role = match require_str(m, "role") {
        Ok(r) => r
        Err(e) => return Err("turn[" + (idx + 1).to_string() + "] " + e)
      }
      let timestamp = match require_str(m, "timestamp") {
        Ok(ts) => ts
        Err(e) => return Err("turn[" + (idx + 1).to_string() + "] " + e)
      }
      let turn_index = match get_int_strict(m, "turn_index", idx + 1) {
        Ok(v) => v
        Err(e) => return Err("turn[" + (idx + 1).to_string() + "] " + e)
      }
      let calls : Array[ToolCall] = []
      match m.get("tool_calls") {
        Some(Array(arr)) =>
          for i = 0; i < arr.length(); i = i + 1 {
            match parse_tool_call(arr[i]) {
              Ok(tc) => calls.push(tc)
              Err(e) => return Err(e)
            }
          }
        Some(_) =>
          return Err(
            "turn[" + (idx + 1).to_string() + "] 'tool_calls' must be an array",
          )
        None => ()
      }
      let content = match get_str_strict(m, "content", "") {
        Ok(v) => v
        Err(e) => return Err("turn[" + (idx + 1).to_string() + "] " + e)
      }
      Ok({ turn_index, role, timestamp, content, tool_calls: calls, })
    }
    _ => Err("turn must be a JSON object")
  }
}

///|
/// Strip an optional leading UTF-8 BOM (U+FEFF) for consistent cross-platform parsing.
fn strip_bom(s : String) -> String {
  if s.has_prefix("\u{FEFF}") {
    let chars = s.to_array()
    let buf = StringBuilder()
    for i = 1; i < chars.length(); i = i + 1 {
      buf.write_char(chars[i])
    }
    buf.to_string()
  } else {
    s
  }
}

///|
/// Internal helper: construct a `Trajectory` from an already-parsed JSON object map.
/// Eliminates duplicate `@json.parse` calls inside `parse_provenance_trajectory_json`.
fn parse_trajectory_from_json_obj(
  m : Map[String, Json],
) -> Result[Trajectory, String] {
  let id = get_str(m, "id", get_str(m, "trajectory_id", ""))
  if id.trim().to_owned() == "" {
    return Err("trajectory missing required 'id' or 'trajectory_id'")
  }
  let turns : Array[Turn] = []
  match m.get("turns") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match parse_turn(arr[i], i) {
          Ok(t) => turns.push(t)
          Err(e) => return Err("trajectory " + id + ": " + e)
        }
      }
    _ => return Err("trajectory " + id + " missing 'turns' array")
  }
  let overall_status = match get_str_strict(m, "overall_status", "success") {
    Ok(v) => v
    Err(e) => return Err("trajectory: " + e)
  }
  let unresolved_items = match get_str_array_strict(m, "unresolved_items") {
    Ok(v) => v
    Err(e) => return Err("trajectory: " + e)
  }
  let referenced_call_ids = match
    get_str_array_strict(m, "referenced_call_ids") {
    Ok(v) => v
    Err(e) => return Err("trajectory: " + e)
  }
  Ok({ id, overall_status, turns, unresolved_items, referenced_call_ids, })
}

///|
/// Parse a single Trajectory JSON string (strips optional leading UTF-8 BOM).
pub fn parse_trajectory_json(input : String) -> Result[Trajectory, String] {
  let clean_input = strip_bom(input)
  match check_no_duplicate_structural_keys(clean_input) {
    Ok(_) => ()
    Err(e) => return Err("JSON parse error: " + e)
  }
  let parsed = @json.parse(clean_input) catch {
    e => return Err("JSON parse error: " + e.to_string())
  }
  match parsed {
    Object(m) => parse_trajectory_from_json_obj(m)
    _ => Err("trajectory root must be a JSON object")
  }
}

///|
/// Parse a multi-line JSONL dataset (strips optional leading UTF-8 BOM; blank lines ignored).
pub fn parse_jsonl(jsonl : String) -> Result[Array[Trajectory], String] {
  let clean_jsonl = strip_bom(jsonl)
  let out : Array[Trajectory] = []
  let mut line_no = 0
  for line in clean_jsonl.split("\n") {
    line_no = line_no + 1
    let trimmed = line.trim().to_owned()
    if trimmed == "" {
      continue
    }
    match parse_trajectory_json(trimmed) {
      Ok(traj) => out.push(traj)
      Err(e) => return Err("line " + line_no.to_string() + ": " + e)
    }
  }
  Ok(out)
}
