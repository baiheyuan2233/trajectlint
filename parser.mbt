///|
/// Helper: extract a String field from a JSON object with a default fallback.
fn get_str(obj : Map[String, Json], key : String, default : String) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => default
  }
}

///|
/// Helper: extract an Int field from a JSON object with a default fallback.
fn get_int(obj : Map[String, Json], key : String, default : Int32) -> Int32 {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => default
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
/// Parse CallStatus string ("success" | "partial" | "failed").
fn parse_call_status(s : String) -> CallStatus {
  match to_ascii_lower(s) {
    "success" | "ok" => Success
    "partial" => Partial
    _ => Failed
  }
}

///|
/// Parse a single ToolCall JSON object.
fn parse_tool_call(j : Json) -> Result[ToolCall, String] {
  match j {
    Object(m) => {
      let call_id = get_str(m, "call_id", "")
      if call_id == "" {
        return Err("tool_call missing required field 'call_id'")
      }
      let content = get_str(m, "content", get_str(m, "extracted_full_text", ""))
      let reported_bytes = get_int(
        m,
        "reported_bytes",
        get_int(m, "extracted_text_bytes", utf8_byte_len(content)),
      )
      Ok({
        call_id,
        tool_name: get_str(m, "tool_name", "http_fetch"),
        url: get_str(m, "url", ""),
        status: parse_call_status(get_str(m, "status", "success")),
        started_at: get_str(m, "started_at", ""),
        finished_at: get_str(m, "finished_at", ""),
        http_status: get_int(m, "http_status", 200),
        content,
        error_snippet: get_str(m, "error_snippet", ""),
        reported_bytes,
      })
    }
    _ => Err("tool_call must be a JSON object")
  }
}

///|
/// Parse a single Turn JSON object.
fn parse_turn(j : Json, idx : Int32) -> Result[Turn, String] {
  match j {
    Object(m) => {
      let calls : Array[ToolCall] = []
      match m.get("tool_calls") {
        Some(Array(arr)) =>
          for i = 0; i < arr.length(); i = i + 1 {
            match parse_tool_call(arr[i]) {
              Ok(tc) => calls.push(tc)
              Err(e) => return Err(e)
            }
          }
        _ => ()
      }
      Ok({
        turn_index: get_int(m, "turn_index", idx + 1),
        role: get_str(m, "role", "user"),
        timestamp: get_str(m, "timestamp", ""),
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
      if id == "" {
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
