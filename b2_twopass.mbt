///|
/// Experiment B2: Two-pass exact duplicate `call_id` scanner and hash-bucket verification helper.
/// Strictly handles RFC 8259 JSON string escapes (delegating escaped tokens to `@json.parse`)
/// and tracks container depth (`root -> turns[] -> tool_calls[] -> call_obj`) so unrelated strings
/// are never misinterpreted as `call_id`s.
/// Bucket lookup ALWAYS verifies exact full-string equality on bucket hit.

///|
priv struct ExactBucketSet {
  buckets : Map[UInt64, Array[String]]
}

///|
fn ExactBucketSet::new() -> ExactBucketSet {
  { buckets: Map([]), }
}

///|
fn ExactBucketSet::hash_with_seed(s : String, seed : UInt64) -> UInt64 {
  let mut h : UInt64 = 14695981039346656037UL ^ seed
  for ch in s {
    h = (h ^ ch.to_int().to_uint64()) * 1099511628211UL
  }
  h
}

///|
/// Insert `s` using hash bucket `hash_fn(s)`. Returns `true` iff `s` already existed (exact match).
fn ExactBucketSet::insert_with_hash(
  self : ExactBucketSet,
  s : String,
  h : UInt64,
) -> Bool {
  match self.buckets.get(h) {
    Some(arr) => {
      for i = 0; i < arr.length(); i = i + 1 {
        if arr[i] == s {
          return true
        }
      }
      arr.push(s)
      false
    }
    None => {
      self.buckets.set(h, [s])
      false
    }
  }
}

///|
/// Decode a raw JSON string literal starting at `quote_idx` (`chars[quote_idx] == '"'`).
/// Returns `(decoded_value, next_index_after_closing_quote)`.
fn read_json_string_exact(
  chars : Array[Char],
  quote_idx : Int32,
) -> (String, Int32) {
  let n = chars.length()
  let mut p = quote_idx + 1
  let mut has_escape = false
  while p < n {
    let c = chars[p]
    if c == '\\' {
      has_escape = true
      p = p + 2
    } else if c == '"' {
      let buf = StringBuilder()
      for k = quote_idx + 1; k < p; k = k + 1 {
        buf.write_char(chars[k])
      }
      let raw_inner = buf.to_string()
      if !has_escape {
        return (raw_inner, p + 1)
      }
      let quoted = "\"" + raw_inner + "\""
      let decoded = match (@json.parse(quoted) catch { _ => Json::null() }) {
        String(v) => v
        _ => raw_inner
      }
      return (decoded, p + 1)
    } else {
      p = p + 1
    }
  }
  ("", n)
}

///|
fn skip_ws(chars : Array[Char], start : Int32) -> Int32 {
  let n = chars.length()
  let mut p = start
  while p < n {
    let c = chars[p]
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
      p = p + 1
    } else {
      break
    }
  }
  p
}

///|
/// Pass-1 extraction of all `call_id` strings inside `root.turns[].tool_calls[].call_id`
/// for a single JSONL trajectory line (zero AST/body allocation).
pub fn scan_line_call_ids(line : String, out : Array[String]) -> Unit {
  let chars = line.to_array()
  let n = chars.length()
  // Container stack codes:
  // 0 = other object, 1 = root object, 2 = turns array, 3 = turn object,
  // 4 = tool_calls array, 5 = call object, 6 = other array
  let stack : Array[Int32] = []
  let mut expect_key_val_kind : Int32 = 0 // 0=none, 1=turns, 2=tool_calls, 3=call_id
  let mut i = 0
  while i < n {
    let c = chars[i]
    if c == '"' {
      let (s, next_i) = read_json_string_exact(chars, i)
      let after_ws = skip_ws(chars, next_i)
      let top = if stack.length() > 0 { stack[stack.length() - 1] } else { -1 }
      if after_ws < n && chars[after_ws] == ':' {
        expect_key_val_kind = if top == 1 && s == "turns" {
          1
        } else if top == 3 && s == "tool_calls" {
          2
        } else if top == 5 && s == "call_id" {
          3
        } else {
          0
        }
        i = after_ws + 1
        continue
      } else {
        if expect_key_val_kind == 3 && top == 5 {
          out.push(s)
        }
        expect_key_val_kind = 0
        i = next_i
        continue
      }
    } else if c == '{' {
      let top = if stack.length() > 0 { stack[stack.length() - 1] } else { -1 }
      let kind = if top == -1 {
        1
      } else if top == 2 {
        3
      } else if top == 4 {
        5
      } else {
        0
      }
      stack.push(kind)
      expect_key_val_kind = 0
    } else if c == '[' {
      let top = if stack.length() > 0 { stack[stack.length() - 1] } else { -1 }
      let kind = if top == 1 && expect_key_val_kind == 1 {
        2
      } else if top == 3 && expect_key_val_kind == 2 {
        4
      } else {
        6
      }
      stack.push(kind)
      expect_key_val_kind = 0
    } else if c == '}' || c == ']' {
      if stack.length() > 0 {
        let _ = stack.pop()
      }
      expect_key_val_kind = 0
    } else if c == ',' {
      expect_key_val_kind = 0
    }
    i = i + 1
  }
}

///|
/// Pass-1 scanner returning exact duplicated `call_id`s across a JSONL stream chunk/buffer.
pub fn b2_find_duplicate_call_ids_jsonl(jsonl : String) -> Array[String] {
  let seen = ExactBucketSet::new()
  let dup_set : Map[String, Bool] = Map([])
  let dups : Array[String] = []
  let line_ids : Array[String] = []
  let clean = strip_bom(jsonl)
  for part in clean.split("\n") {
    let trimmed = part.trim().to_owned()
    if trimmed == "" {
      continue
    }
    line_ids.clear()
    scan_line_call_ids(trimmed, line_ids)
    for k = 0; k < line_ids.length(); k = k + 1 {
      let cid = line_ids[k]
      let h = ExactBucketSet::hash_with_seed(cid, 0UL)
      if seen.insert_with_hash(cid, h) && !dup_set.contains(cid) {
        dup_set.set(cid, true)
        dups.push(cid)
      }
    }
  }
  dups
}

///|
/// Render exact duplicated `call_id` strings as a RFC 8259 JSON string array.
pub fn b2_scan_dup_ids_json(jsonl : String) -> String {
  let dups = b2_find_duplicate_call_ids_jsonl(jsonl)
  let buf = StringBuilder()
  buf.write_char('[')
  for i = 0; i < dups.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_char('"')
    buf.write_string(escape_json_str(dups[i]))
    buf.write_char('"')
  }
  buf.write_char(']')
  buf.to_string()
}

///|
/// Parse a JSON string array produced by `b2_scan_dup_ids_json`.
pub fn b2_parse_dup_ids_json(
  dup_json : String,
) -> Result[Array[String], String] {
  let parsed = @json.parse(dup_json) catch { e => return Err(e.to_string()) }
  let out : Array[String] = []
  match parsed {
    Array(arr) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          String(s) => out.push(s)
          _ => return Err("dup_json must contain only strings")
        }
      }
    _ => return Err("dup_json must be a JSON array")
  }
  Ok(out)
}

///|
test "ExactBucketSet resolves forced hash-bucket collision via full string comparison" {
  let set = ExactBucketSet::new()
  // Force both distinct strings into identical bucket 42UL
  assert_false(set.insert_with_hash("alpha_id", 42UL))
  assert_false(set.insert_with_hash("beta_id", 42UL))
  assert_true(set.insert_with_hash("alpha_id", 42UL))
  assert_true(set.insert_with_hash("beta_id", 42UL))
}
