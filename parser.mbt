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
/// Helper: extract an Array[String] field from a JSON object.
fn get_str_array(obj : Map[String, Json], key : String) -> Array[String] {
  let out : Array[String] = []
  match obj.get(key) {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          String(s) => out.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  out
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
      let status_str = match require_str(m, "status") {
        Ok(v) => v
        Err(_) => "success"
      }
      let status = match parse_call_status(status_str) {
        Ok(st) => st
        Err(e) => return Err("tool_call " + call_id + ": " + e)
      }
      let started_at = match require_str(m, "started_at") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + call_id + " " + e)
      }
      let finished_at = match require_str(m, "finished_at") {
        Ok(v) => v
        Err(e) => return Err("tool_call " + call_id + " " + e)
      }
      let content = get_str(m, "content", get_str(m, "extracted_full_text", ""))
      let http_status = match get_int_strict(m, "http_status", 200) {
        Ok(v) => v
        Err(e) => return Err("tool_call " + call_id + " " + e)
      }
      let default_bytes = utf8_byte_len(content)
      let reported_bytes = match m.get("reported_bytes") {
        Some(_) =>
          match get_int_strict(m, "reported_bytes", default_bytes) {
            Ok(v) => v
            Err(e) => return Err("tool_call " + call_id + " " + e)
          }
        None =>
          match get_int_strict(m, "extracted_text_bytes", default_bytes) {
            Ok(v) => v
            Err(e) => return Err("tool_call " + call_id + " " + e)
          }
      }
      Ok({
        call_id,
        tool_name: get_str(m, "tool_name", "http_fetch"),
        url: get_str(m, "url", ""),
        status,
        started_at,
        finished_at,
        http_status,
        content,
        error_snippet: get_str(m, "error_snippet", ""),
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
      Ok({
        turn_index,
        role,
        timestamp,
        content: get_str(m, "content", ""),
        tool_calls: calls,
      })
    }
    _ => Err("turn must be a JSON object")
  }
}

///|
/// Parse a single Trajectory JSON string.
pub fn parse_trajectory_json(input : String) -> Result[Trajectory, String] {
  let parsed = @json.parse(input) catch {
    e => return Err("JSON parse error: " + e.to_string())
  }
  match parsed {
    Object(m) => {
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
      Ok({
        id,
        overall_status: get_str(m, "overall_status", "success"),
        turns,
        unresolved_items: get_str_array(m, "unresolved_items"),
        referenced_call_ids: get_str_array(m, "referenced_call_ids"),
      })
    }
    _ => Err("trajectory root must be a JSON object")
  }
}

///|
/// Parse a multi-line JSONL dataset (blank lines ignored) into `Array[Trajectory]`.
pub fn parse_jsonl(jsonl : String) -> Result[Array[Trajectory], String] {
  let lines = jsonl.split("\n").collect()
  let out : Array[Trajectory] = []
  for i = 0; i < lines.length(); i = i + 1 {
    let trimmed = lines[i].trim().to_owned()
    if trimmed == "" {
      continue
    }
    match parse_trajectory_json(trimmed) {
      Ok(traj) => out.push(traj)
      Err(e) => return Err("line " + (i + 1).to_string() + ": " + e)
    }
  }
  Ok(out)
}
