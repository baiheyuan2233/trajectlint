///|
/// Experiment B2: Two-pass exact duplicate `call_id` scanner with:
/// - Strict RFC 8259 duplicate structural key rejection (including escaped equivalent keys)
/// - Dual 64-bit (128-bit) streaming snapshot digest + length verification across Pass 1 and Pass 2
/// - Zero-`to_array()` UTF-16 code-unit scanning and zero-allocation skipping of body strings
/// - Exact full-string equality check on hash-bucket hit (never trusts hash alone)
/// - Incremental streaming `B2TwoPassSession` (zero whole-file `readFileSync`)

///|
let max_b2_line_units : Int32 = 16 * 1024 * 1024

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
/// Insert `s` using hash bucket `h`. Returns `true` iff `s` already existed (exact match).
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
/// Update dual 64-bit streaming snapshot digest (128-bit combined) over raw UTF-16 code units.
/// Uses native 32-bit FNV-1a/mix lanes packed into two UInt64 values so JS avoids emulated 64-bit mul.
fn snapshot_hash_update(
  s : String,
  len : Int64,
  h1 : UInt64,
  h2 : UInt64,
) -> (Int64, UInt64, UInt64) {
  let n = s.length()
  let mut a : UInt32 = (h1 & 0xFFFFFFFFUL).to_uint()
  let mut b : UInt32 = (h1 >> 32).to_uint()
  let mut c : UInt32 = (h2 & 0xFFFFFFFFUL).to_uint()
  let mut d : UInt32 = (h2 >> 32).to_uint()
  let base = len.to_int().reinterpret_as_uint()
  for i = 0; i < n; i = i + 1 {
    let cu = s.code_unit_at(i).to_uint()
    let pos = base + i.reinterpret_as_uint()
    a = (a ^ cu) * 16777619U
    b = (b ^ (cu + pos)) * 2246822519U
    c = (c ^ ((cu << 5) | (cu >> 11))) * 3266489917U
    d = (d ^ (cu ^ 0x9E37U)) * 668265263U
  }
  let nh1 = a.to_uint64() | (b.to_uint64() << 32)
  let nh2 = c.to_uint64() | (d.to_uint64() << 32)
  (len + n.to_int64(), nh1, nh2)
}

///|
fn uint64_to_hex(v : UInt64) -> String {
  let buf = StringBuilder()
  for shift = 60; shift >= 0; shift = shift - 4 {
    let nibble = ((v >> shift) & 0xFUL).to_int()
    let ch = if nibble < 10 {
      Int32::unsafe_to_char(48 + nibble)
    } else {
      Int32::unsafe_to_char(87 + nibble)
    }
    buf.write_char(ch)
  }
  buf.to_string()
}

///|
fn hex_to_uint64(s : String) -> Result[UInt64, String] {
  if s.length() != 16 {
    return Err("invalid hex digest length")
  }
  let mut v : UInt64 = 0UL
  for i = 0; i < 16; i = i + 1 {
    let c = s.code_unit_at(i).to_int()
    let d = if c >= 48 && c <= 57 {
      c - 48
    } else if c >= 97 && c <= 102 {
      c - 87
    } else if c >= 65 && c <= 70 {
      c - 55
    } else {
      return Err("invalid hex character in digest")
    }
    v = (v << 4) | d.to_uint64()
  }
  Ok(v)
}

///|
fn is_ws_cu(cu : Int32) -> Bool {
  cu == 32 || cu == 9 || cu == 13 || cu == 10
}

///|
fn skip_ws_cu(s : String, start : Int32) -> Int32 {
  let n = s.length()
  let mut p = start
  while p < n && is_ws_cu(s.code_unit_at(p).to_int()) {
    p = p + 1
  }
  p
}

///|
/// Skip a JSON string literal starting at `quote_idx` with ZERO heap allocation.
/// Returns `(end_quote_idx, has_escape)` or `(-1, false)` if unterminated.
fn scan_json_str_bounds(s : String, quote_idx : Int32) -> (Int32, Bool) {
  let n = s.length()
  let mut p = quote_idx + 1
  let mut has_escape = false
  while p < n {
    let cu = s.code_unit_at(p).to_int()
    if cu == 92 {
      // '\\'
      has_escape = true
      p = p + 2
    } else if cu == 34 {
      // '"'
      return (p, has_escape)
    } else {
      p = p + 1
    }
  }
  (-1, false)
}

///|
fn decode_json_str_span(
  s : String,
  quote_idx : Int32,
  end_quote : Int32,
  has_escape : Bool,
) -> String {
  if !has_escape {
    return s[quote_idx + 1:end_quote].to_owned()
  }
  let quoted = s[quote_idx:end_quote + 1].to_owned()
  match (@json.parse(quoted) catch { _ => Json::null() }) {
    String(v) => v
    _ => s[quote_idx + 1:end_quote].to_owned()
  }
}

///|
fn contains_str(arr : Array[String], target : String) -> Bool {
  for i = 0; i < arr.length(); i = i + 1 {
    if arr[i] == target {
      return true
    }
  }
  false
}

///|
/// Per-object seen-key tracker: linear scan on small objects (<= 16 keys, zero Map alloc),
/// spilling to Map[String, Bool] above 16 keys for O(K) worst-case performance.
priv struct ObjKeySet {
  small : Array[String]
  mut large : Map[String, Bool]?
}

///|
fn ObjKeySet::new() -> ObjKeySet {
  { small: [], large: None, }
}

///|
/// Returns true if `key` was already present in this JSON object.
fn ObjKeySet::insert(self : ObjKeySet, key : String) -> Bool {
  match self.large {
    Some(m) =>
      if m.contains(key) {
        true
      } else {
        m.set(key, true)
        false
      }
    None =>
      if contains_str(self.small, key) {
        true
      } else if self.small.length() < 16 {
        self.small.push(key)
        false
      } else {
        let m : Map[String, Bool] = Map([])
        for i = 0; i < self.small.length(); i = i + 1 {
          m.set(self.small[i], true)
        }
        m.set(key, true)
        self.small.clear()
        self.large = Some(m)
        false
      }
  }
}

///|
/// Reject ANY duplicate decoded JSON key within the same object (including escaped
/// equivalent keys such as `"call\u005fids"` / `"call_ids"` and `"\u0069d"` / `"id"`).
/// Covers `id`, `content`, `call_ids`, `claim_id`, `tool_name`, `http_status`,
/// `citations`, `cited_call_ids`, `turns`, `tool_calls`, `call_id`, and all other keys.
/// Distinct objects sharing the same key name and JSON text inside string values are allowed.
pub fn check_no_duplicate_json_keys(raw : String) -> Result[Unit, String] {
  let clean = strip_bom(raw)
  let n = clean.length()
  // Stack entries: Some(ObjKeySet) for objects, None for arrays
  let stack : Array[ObjKeySet?] = []
  let max_depth = 128
  let mut i = 0
  while i < n {
    let cu = clean.code_unit_at(i).to_int()
    if cu == 34 {
      // '"'
      let (end_q, has_esc) = scan_json_str_bounds(clean, i)
      if end_q < 0 {
        return Err("unterminated JSON string")
      }
      let after_ws = skip_ws_cu(clean, end_q + 1)
      if after_ws < n && clean.code_unit_at(after_ws).to_int() == 58 {
        // ':' -> object key!
        let key = decode_json_str_span(clean, i, end_q, has_esc)
        if stack.length() > 0 {
          match stack[stack.length() - 1] {
            Some(seen) =>
              if seen.insert(key) {
                return Err("duplicate JSON key '" + key + "'")
              }
            None => ()
          }
        }
        i = after_ws + 1
        continue
      }
      i = end_q + 1
      continue
    } else if cu == 123 {
      // '{'
      if stack.length() >= max_depth {
        return Err("JSON nesting depth exceeds limit")
      }
      stack.push(Some(ObjKeySet::new()))
    } else if cu == 91 {
      // '['
      if stack.length() >= max_depth {
        return Err("JSON nesting depth exceeds limit")
      }
      stack.push(None)
    } else if cu == 125 || cu == 93 {
      // '}' or ']'
      if stack.length() > 0 {
        let _ = stack.pop()
      }
    }
    i = i + 1
  }
  Ok(())
}

///|
/// Backwards-compatible alias delegating to `check_no_duplicate_json_keys` (now rejects ALL
/// duplicate decoded keys within the same JSON object, not just a partial allowlist).
pub fn check_no_duplicate_structural_keys(raw : String) -> Result[Unit, String] {
  check_no_duplicate_json_keys(raw)
}

///|
/// Pass-1 extraction of all `call_id` strings inside `root.turns[].tool_calls[].call_id`
/// for a single JSONL trajectory line (zero AST/body allocation).
/// Rejects ANY duplicate decoded JSON key within the same object identically to `parse_trajectory_json`.
pub fn scan_line_call_ids_checked(
  line : String,
  out : Array[String],
) -> Result[Unit, String] {
  let n = line.length()
  // Container stack codes:
  // 0 = other object, 1 = root object, 2 = turns array, 3 = turn object,
  // 4 = tool_calls array, 5 = call object, 6 = other array
  let stack : Array[Int32] = []
  let seen_stack : Array[ObjKeySet?] = []
  let mut expect_key_val_kind : Int32 = 0 // 0=none, 1=turns, 2=tool_calls, 3=call_id
  let mut i = 0
  while i < n {
    let cu = line.code_unit_at(i).to_int()
    if cu == 34 {
      let (end_q, has_esc) = scan_json_str_bounds(line, i)
      if end_q < 0 {
        return Err("unterminated JSON string")
      }
      let after_ws = skip_ws_cu(line, end_q + 1)
      let top = if stack.length() > 0 { stack[stack.length() - 1] } else { -1 }
      if after_ws < n && line.code_unit_at(after_ws).to_int() == 58 {
        let key = decode_json_str_span(line, i, end_q, has_esc)
        if seen_stack.length() > 0 {
          match seen_stack[seen_stack.length() - 1] {
            Some(seen) =>
              if seen.insert(key) {
                return Err("duplicate JSON key '" + key + "'")
              }
            None => ()
          }
        }
        expect_key_val_kind = if top == 1 && key == "turns" {
          1
        } else if top == 3 && key == "tool_calls" {
          2
        } else if top == 5 && key == "call_id" {
          3
        } else {
          0
        }
        i = after_ws + 1
        continue
      } else {
        if expect_key_val_kind == 3 && top == 5 {
          out.push(decode_json_str_span(line, i, end_q, has_esc))
        }
        expect_key_val_kind = 0
        i = end_q + 1
        continue
      }
    } else if cu == 123 {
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
      seen_stack.push(Some(ObjKeySet::new()))
      expect_key_val_kind = 0
    } else if cu == 91 {
      let top = if stack.length() > 0 { stack[stack.length() - 1] } else { -1 }
      let kind = if top == 1 && expect_key_val_kind == 1 {
        2
      } else if top == 3 && expect_key_val_kind == 2 {
        4
      } else {
        6
      }
      stack.push(kind)
      seen_stack.push(None)
      expect_key_val_kind = 0
    } else if cu == 125 || cu == 93 {
      if stack.length() > 0 {
        let _ = stack.pop()
        let _ = seen_stack.pop()
      }
      expect_key_val_kind = 0
    } else if cu == 44 {
      expect_key_val_kind = 0
    }
    i = i + 1
  }
  Ok(())
}

///|
/// Convenience wrapper (keeps existing signature for unit tests).
pub fn scan_line_call_ids(line : String, out : Array[String]) -> Unit {
  let _ = scan_line_call_ids_checked(line, out)
}

///|
/// Pass-1 scanner returning exact duplicated `call_id`s across a JSONL buffer.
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
    match scan_line_call_ids_checked(trimmed, line_ids) {
      Ok(_) => ()
      Err(_) => return []
    }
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
/// Incremental streaming two-pass B2 session with strict snapshot binding across Pass 1 and Pass 2.
pub struct B2TwoPassSession {
  config : ProvenanceConfig
  publishable_strict : Bool
  max_findings : Int32
  mut phase : Int32 // 1 = pass1, 2 = pass2, 3 = finished, -1 = failed/aborted
  mut failed_err : String?
  mut p1_line_no : Int32
  p1_pending : Array[String]
  mut p1_pending_len : Int32
  mut p1_bom_stripped : Bool
  mut p1_len : Int64
  mut p1_h1 : UInt64
  mut p1_h2 : UInt64
  seen_buckets : Map[UInt64, Array[String]]
  dup_set : Map[String, Bool]
  dup_list : Array[String]
  mut pass2_sess : ProvenanceStreamSession?
  mut final_rule_counts : Map[String, Int32]
}

///|
pub fn B2TwoPassSession::new(
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
  max_findings~ : Int32 = 2000,
) -> B2TwoPassSession {
  {
    config,
    publishable_strict: false,
    max_findings,
    phase: 1,
    failed_err: None,
    p1_line_no: 0,
    p1_pending: [],
    p1_pending_len: 0,
    p1_bom_stripped: false,
    p1_len: 0L,
    p1_h1: 14695981039346656037UL,
    p1_h2: 0x243F6A8885A308D3UL,
    seen_buckets: Map([]),
    dup_set: Map([]),
    dup_list: [],
    pass2_sess: None,
    final_rule_counts: Map([]),
  }
}

///|
/// Create a strict publishable two-pass B2 session with snapshot verification and full
/// CLI-parity schema, clean-ID, and all-key duplicate JSON rejection natively in MoonBit.
pub fn B2TwoPassSession::new_publishable(
  config~ : ProvenanceConfig = ProvenanceConfig::strict(),
  max_findings~ : Int32 = 2000,
) -> B2TwoPassSession {
  {
    ..B2TwoPassSession::new(
      config={ ..config, strict_provenance: true, },
      max_findings~,
    ),
    publishable_strict: true,
  }
}

///|
fn B2TwoPassSession::poison(self : B2TwoPassSession, err : String) -> String {
  self.phase = -1
  self.failed_err = Some(err)
  self.p1_pending.clear()
  self.p1_pending_len = 0
  self.seen_buckets.clear()
  self.final_rule_counts.clear()
  self.dup_set.clear()
  self.dup_list.clear()
  match self.pass2_sess {
    Some(s) => s.abort()
    None => ()
  }
  self.pass2_sess = None
  err
}

///|
pub fn B2TwoPassSession::abort(self : B2TwoPassSession) -> Unit {
  if self.phase != 3 && self.phase != -1 {
    let _ = self.poison("B2 session aborted")
  }
}

///|
fn B2TwoPassSession::process_p1_line(
  self : B2TwoPassSession,
  raw_line : String,
) -> Result[Unit, String] {
  self.p1_line_no = self.p1_line_no + 1
  if raw_line.length() > max_b2_line_units {
    return Err(
      self.poison(
        "line " + self.p1_line_no.to_string() + ": exceeds streaming limit",
      ),
    )
  }
  let trimmed = raw_line.trim().to_owned()
  if trimmed == "" {
    return Ok(())
  }
  let line_ids : Array[String] = []
  match scan_line_call_ids_checked(trimmed, line_ids) {
    Ok(_) => ()
    Err(e) =>
      return Err(self.poison("line " + self.p1_line_no.to_string() + ": " + e))
  }
  for k = 0; k < line_ids.length(); k = k + 1 {
    let cid = line_ids[k]
    let h = ExactBucketSet::hash_with_seed(cid, 0UL)
    let mut is_dup = false
    match self.seen_buckets.get(h) {
      Some(arr) => {
        for ai = 0; ai < arr.length(); ai = ai + 1 {
          if arr[ai] == cid {
            is_dup = true
            break
          }
        }
        if !is_dup {
          arr.push(cid)
        }
      }
      None => self.seen_buckets.set(h, [cid])
    }
    if is_dup && !self.dup_set.contains(cid) {
      self.dup_set.set(cid, true)
      self.dup_list.push(cid)
    }
  }
  Ok(())
}

///|
fn B2TwoPassSession::drain_p1_pending(
  self : B2TwoPassSession,
  suffix : String,
) -> String {
  if self.p1_pending.length() == 0 {
    return suffix
  }
  let buf = StringBuilder()
  for i = 0; i < self.p1_pending.length(); i = i + 1 {
    buf.write_string(self.p1_pending[i])
  }
  buf.write_string(suffix)
  self.p1_pending.clear()
  self.p1_pending_len = 0
  buf.to_string()
}

///|
pub fn B2TwoPassSession::feed_pass1(
  self : B2TwoPassSession,
  chunk : String,
) -> Result[Unit, String] {
  if self.phase == -1 {
    return Err(
      match self.failed_err {
        Some(e) => e
        None => "B2 session failed"
      },
    )
  }
  if self.phase != 1 {
    return Err(self.poison("B2 feed_pass1 called outside pass 1"))
  }
  if chunk == "" {
    return Ok(())
  }
  let mut data = chunk
  if !self.p1_bom_stripped {
    data = strip_bom(data)
    self.p1_bom_stripped = true
    if data == "" {
      return Ok(())
    }
  }
  let (nl, nh1, nh2) = snapshot_hash_update(
    data,
    self.p1_len,
    self.p1_h1,
    self.p1_h2,
  )
  self.p1_len = nl
  self.p1_h1 = nh1
  self.p1_h2 = nh2

  let mut first = true
  let mut prev = ""
  let mut has_prev = false
  for part in data.split("\n") {
    let s = part.to_owned()
    if has_prev {
      let line = if first {
        first = false
        self.drain_p1_pending(prev)
      } else {
        prev
      }
      match self.process_p1_line(line) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    }
    prev = s
    has_prev = true
  }
  if has_prev && prev != "" {
    self.p1_pending_len = self.p1_pending_len + prev.length()
    if self.p1_pending_len > max_b2_line_units {
      return Err(
        self.poison(
          "line " +
          (self.p1_line_no + 1).to_string() +
          ": exceeds streaming limit",
        ),
      )
    }
    self.p1_pending.push(prev)
  }
  Ok(())
}

///|
pub fn B2TwoPassSession::begin_pass2(
  self : B2TwoPassSession,
) -> Result[Unit, String] {
  if self.phase == -1 {
    return Err(
      match self.failed_err {
        Some(e) => e
        None => "B2 session failed"
      },
    )
  }
  if self.phase != 1 {
    return Err(self.poison("B2 begin_pass2 called outside pass 1"))
  }
  let tail = self.drain_p1_pending("")
  if tail.trim().to_owned() != "" {
    match self.process_p1_line(tail) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  }
  // Eagerly release Pass-1 bucket set before starting Pass 2!
  self.seen_buckets.clear()
  self.final_rule_counts.clear()
  self.dup_set.clear()
  let p2 = ProvenanceStreamSession::new_with_known_dups_snapshot(
    self.dup_list,
    self.p1_len,
    self.p1_h1,
    self.p1_h2,
    config=self.config,
    max_findings=self.max_findings,
    publishable_strict=self.publishable_strict,
  )
  self.dup_list.clear()
  self.pass2_sess = Some(p2)
  self.phase = 2
  Ok(())
}

///|
pub fn B2TwoPassSession::feed_pass2(
  self : B2TwoPassSession,
  chunk : String,
) -> Result[Unit, String] {
  if self.phase == -1 {
    return Err(
      match self.failed_err {
        Some(e) => e
        None => "B2 session failed"
      },
    )
  }
  if self.phase != 2 {
    return Err(self.poison("B2 feed_pass2 called outside pass 2"))
  }
  match self.pass2_sess {
    Some(p2) =>
      match p2.feed_jsonl(chunk) {
        Ok(_) => Ok(())
        Err(e) => Err(self.poison(e))
      }
    None => Err(self.poison("B2 missing pass 2 session"))
  }
}

///|
/// Return a snapshot of exact pre-truncation per-rule counts after `finish()`.
pub fn B2TwoPassSession::rule_counts_snapshot(
  self : B2TwoPassSession,
) -> Map[String, Int32] {
  let out : Map[String, Int32] = Map([])
  for kv in self.final_rule_counts.iter() {
    if kv.1 > 0 {
      out.set(kv.0, kv.1)
    }
  }
  out
}

///|
pub fn B2TwoPassSession::finish(
  self : B2TwoPassSession,
) -> Result[(ProvenanceAuditReport, Int32), String] {
  if self.phase == -1 {
    return Err(
      match self.failed_err {
        Some(e) => e
        None => "B2 session failed"
      },
    )
  }
  if self.phase != 2 {
    return Err(self.poison("B2 finish called outside pass 2"))
  }
  match self.pass2_sess {
    Some(p2) => {
      self.phase = 3
      self.pass2_sess = None
      match p2.finish() {
        Ok(rep) => {
          self.final_rule_counts = p2.rule_counts_snapshot()
          Ok((rep, p2.truncated_findings_count()))
        }
        Err(e) => Err(self.poison(e))
      }
    }
    None => Err(self.poison("B2 missing pass 2 session"))
  }
}

///|
/// Sealed snapshot token JSON produced by Pass 1 for low-level `b2_scan_dup_ids` + `b2_stream_begin`.
/// Returns `""` on duplicate structural keys or malformed lines.
pub fn b2_scan_dup_ids_json(jsonl : String) -> String {
  let sess = B2TwoPassSession::new()
  match sess.feed_pass1(jsonl) {
    Ok(_) => ()
    Err(_) => return ""
  }
  let tail = sess.drain_p1_pending("")
  if tail.trim().to_owned() != "" {
    match sess.process_p1_line(tail) {
      Ok(_) => ()
      Err(_) => return ""
    }
  }
  let buf = StringBuilder()
  buf.write_string("{\"dups\":[")
  for i = 0; i < sess.dup_list.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_char('"')
    buf.write_string(escape_json_str(sess.dup_list[i]))
    buf.write_char('"')
  }
  buf.write_string("],\"len\":")
  buf.write_string(sess.p1_len.to_string())
  buf.write_string(",\"h1\":\"")
  buf.write_string(uint64_to_hex(sess.p1_h1))
  buf.write_string("\",\"h2\":\"")
  buf.write_string(uint64_to_hex(sess.p1_h2))
  buf.write_string("\"}")
  buf.to_string()
}

///|
/// Parse a sealed snapshot token produced by `b2_scan_dup_ids_json`.
/// Rejects bare arrays or tokens missing snapshot length/digests!
pub fn b2_parse_snapshot_token(
  token_json : String,
) -> Result[(Array[String], Int64, UInt64, UInt64), String] {
  let parsed = @json.parse(token_json) catch { e => return Err(e.to_string()) }
  let obj = match parsed {
    Object(m) => m
    _ => return Err("B2 snapshot token must be a JSON object")
  }
  let dups : Array[String] = []
  match obj.get("dups") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          String(s) => dups.push(s)
          _ => return Err("dups must contain only strings")
        }
      }
    _ => return Err("snapshot token missing dups array")
  }
  let snap_len : Int64 = match obj.get("len") {
    Some(Number(n, ..)) =>
      if n < 0.0 {
        return Err("snapshot len must be non-negative")
      } else {
        n.to_int64()
      }
    _ => return Err("snapshot token missing len")
  }
  let h1 = match obj.get("h1") {
    Some(String(s)) =>
      match hex_to_uint64(s) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
    _ => return Err("snapshot token missing h1")
  }
  let h2 = match obj.get("h2") {
    Some(String(s)) =>
      match hex_to_uint64(s) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
    _ => return Err("snapshot token missing h2")
  }
  Ok((dups, snap_len, h1, h2))
}

///|
test "ExactBucketSet resolves forced hash-bucket collision via full string comparison" {
  let set = ExactBucketSet::new()
  assert_false(set.insert_with_hash("alpha_id", 42UL))
  assert_false(set.insert_with_hash("beta_id", 42UL))
  assert_true(set.insert_with_hash("alpha_id", 42UL))
  assert_true(set.insert_with_hash("beta_id", 42UL))
}

///|
test "check_no_duplicate_structural_keys rejects shadow and escaped equivalent keys" {
  let shadow = "{\"id\":\"t1\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"hi\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"ok\",\"tool_calls\":[{\"call_id\":\"x_1\",\"call_id\":\"x_2\",\"tool_name\":\"t\",\"url\":\"\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"x\"}]}]}"
  assert_true(check_no_duplicate_structural_keys(shadow) is Err(_))
  let esc_key = "{\"id\":\"t1\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"hi\"}],\"t\\u0075rns\":[]}"
  assert_true(check_no_duplicate_structural_keys(esc_key) is Err(_))
  let esc_cid = "{\"id\":\"t1\",\"turns\":[{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"ok\",\"tool_calls\":[{\"call_id\":\"a\",\"call\\u005fid\":\"b\",\"tool_name\":\"t\",\"url\":\"\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"x\"}]}]}"
  assert_true(check_no_duplicate_structural_keys(esc_cid) is Err(_))
  // Same key in different objects MUST be allowed
  let two_calls = "{\"id\":\"t1\",\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-29T10:00:00Z\",\"content\":\"hi\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":\"2026-12-29T10:00:02Z\",\"content\":\"ok\",\"tool_calls\":[{\"call_id\":\"a\",\"tool_name\":\"t\",\"url\":\"\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"x\"},{\"call_id\":\"b\",\"tool_name\":\"t\",\"url\":\"\",\"status\":\"success\",\"started_at\":\"2026-12-29T10:00:01Z\",\"finished_at\":\"2026-12-29T10:00:02Z\",\"http_status\":200,\"content\":\"y\"}]}]}"
  assert_true(check_no_duplicate_structural_keys(two_calls) is Ok(_))
}

///|
test "check_no_duplicate_json_keys rejects call_ids, content, id, tool_name, http_status and escapes" {
  assert_true(
    check_no_duplicate_json_keys(
      "{\"call_ids\":[\"call_2\"],\"call_ids\":[\"call_1\"]}",
    )
    is Err(_),
  )
  assert_true(
    check_no_duplicate_json_keys(
      "{\"call_ids\":[\"call_2\"],\"call\\u005fids\":[\"call_1\"]}",
    )
    is Err(_),
  )
  assert_true(
    check_no_duplicate_json_keys(
      "{\"content\":\"marker@trace.invalid\",\"content\":\"clean\"}",
    )
    is Err(_),
  )
  assert_true(
    check_no_duplicate_json_keys("{\"id\":\"shadow\",\"id\":\"real\"}")
    is Err(_),
  )
  assert_true(
    check_no_duplicate_json_keys("{\"\\u0069d\":\"shadow\",\"id\":\"real\"}")
    is Err(_),
  )
  assert_true(
    check_no_duplicate_json_keys("{\"tool_name\":\"a\",\"tool_name\":\"b\"}")
    is Err(_),
  )
  assert_true(
    check_no_duplicate_json_keys("{\"http_status\":200,\"http_status\":500}")
    is Err(_),
  )
  assert_true(
    check_no_duplicate_json_keys("{\"claim_id\":\"c1\",\"claim_id\":\"c2\"}")
    is Err(_),
  )
  // Embedded duplicate-key JSON inside a string value MUST remain untouched (allowed)
  assert_true(
    check_no_duplicate_json_keys(
      "{\"content\":\"{\\\"id\\\":\\\"a\\\",\\\"id\\\":\\\"b\\\"}\"}",
    )
    is Ok(_),
  )
  // Distinct nested objects sharing keys MUST remain allowed
  assert_true(
    check_no_duplicate_json_keys(
      "{\"id\":\"1\",\"turns\":[{\"content\":\"a\"},{\"content\":\"b\"}]}",
    )
    is Ok(_),
  )
  // >16 keys object spill to Map still catches duplicates
  let mut big = "{"
  for k = 0; k < 20; k = k + 1 {
    big = big + "\"k" + k.to_string() + "\":" + k.to_string() + ","
  }
  assert_true(check_no_duplicate_json_keys(big + "\"k0\":99}") is Err(_))
  assert_true(check_no_duplicate_json_keys(big + "\"k99\":99}") is Ok(_))
  // BOM prefix + CRLF whitespace + depth > 128 limit
  assert_true(
    check_no_duplicate_json_keys("\u{feff}{\"a\":1,\r\n\"b\":[{\"a\":2}]}")
    is Ok(_),
  )
  let mut deep = ""
  for _d = 0; _d < 130; _d = _d + 1 {
    deep = deep + "{\"a\":"
  }
  deep = deep + "1"
  for _d = 0; _d < 130; _d = _d + 1 {
    deep = deep + "}"
  }
  assert_true(check_no_duplicate_json_keys(deep) is Err(_))
}
