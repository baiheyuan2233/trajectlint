///|
/// Exact UTF-8 byte length of a MoonBit String (handles ASCII, CJK, and surrogate pairs).
pub fn utf8_byte_len(s : String) -> Int32 {
  let mut bytes = 0
  for ch in s {
    let cp = ch.to_int()
    if cp <= 0x7F {
      bytes = bytes + 1
    } else if cp <= 0x7FF {
      bytes = bytes + 2
    } else if cp <= 0xFFFF {
      bytes = bytes + 3
    } else {
      bytes = bytes + 4
    }
  }
  bytes
}

///|
/// Fast, deterministic 64-bit FNV-1a content fingerprint (hex string) for exact deduplication.
pub fn content_fingerprint(s : String) -> String {
  let mut hash : UInt64 = 14695981039346656037UL
  let prime : UInt64 = 1099511628211UL
  for ch in s {
    let cp = ch.to_int().to_uint64()
    hash = (hash ^ (cp & 0xFFUL)) * prime
    if cp > 0xFFUL {
      hash = (hash ^ ((cp >> 8) & 0xFFUL)) * prime
    }
    if cp > 0xFFFFUL {
      hash = (hash ^ ((cp >> 16) & 0xFFUL)) * prime
    }
  }
  let buf = StringBuilder()
  for shift = 60; shift >= 0; shift = shift - 4 {
    let nibble = ((hash >> shift) & 0xFUL).to_int()
    let c = if nibble < 10 {
      Int32::unsafe_to_char(48 + nibble)
    } else {
      Int32::unsafe_to_char(87 + nibble)
    }
    buf.write_char(c)
  }
  buf.to_string()
}

///|
/// Zero-allocation fast path when `s` contains no ASCII uppercase letters ('A'..'Z').
fn to_ascii_lower(s : String) -> String {
  let n = s.length()
  let mut i = 0
  while i < n {
    let cu = s.code_unit_at(i).to_int()
    if cu >= 65 && cu <= 90 {
      break
    }
    i = i + 1
  }
  if i == n {
    return s
  }
  let buf = StringBuilder()
  if i > 0 {
    buf.write_string(s[0:i].to_owned())
  }
  while i < n {
    let cu = s.code_unit_at(i).to_int()
    if cu >= 65 && cu <= 90 {
      buf.write_char(Int32::unsafe_to_char(cu + 32))
    } else {
      buf.write_char(Int32::unsafe_to_char(cu))
    }
    i = i + 1
  }
  buf.to_string()
}

///|
fn contains_ci(haystack : String, needle : String) -> Bool {
  to_ascii_lower(haystack).contains(to_ascii_lower(needle))
}

///|
fn chars_slice(chars : Array[Char], start : Int32, end : Int32) -> String {
  let s = if start < 0 { 0 } else { start }
  let e = if end > chars.length() { chars.length() } else { end }
  let buf = StringBuilder()
  for i = s; i < e; i = i + 1 {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn is_ascii_alpha(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

///|
fn is_ascii_alnum(c : Char) -> Bool {
  is_ascii_alpha(c) || is_ascii_digit(c)
}

///|
fn starts_with_ci_at(
  chars : Array[Char],
  pos : Int32,
  prefix : Array[Char],
) -> Bool {
  if pos + prefix.length() > chars.length() {
    return false
  }
  for i = 0; i < prefix.length(); i = i + 1 {
    let a = chars[pos + i]
    let b = prefix[i]
    let la = if a >= 'A' && a <= 'Z' {
      Int32::unsafe_to_char(a.to_int() + 32)
    } else {
      a
    }
    let lb = if b >= 'A' && b <= 'Z' {
      Int32::unsafe_to_char(b.to_int() + 32)
    } else {
      b
    }
    if la != lb {
      return false
    }
  }
  true
}

///|
/// Apply non-overlapping `(start, end, replacement)` spans onto `chars`.
/// Spans are sorted by start index; overlapping spans are merged/skipped safely.
fn apply_spans(
  chars : Array[Char],
  spans : Array[(Int32, Int32, String)],
) -> String {
  if spans.length() == 0 {
    return chars_slice(chars, 0, chars.length())
  }
  // Simple insertion sort by (start asc, end desc)
  for i = 1; i < spans.length(); i = i + 1 {
    let cur = spans[i]
    let mut j = i - 1
    while j >= 0 &&
          (spans[j].0 > cur.0 || (spans[j].0 == cur.0 && spans[j].1 < cur.1)) {
      spans[j + 1] = spans[j]
      j = j - 1
    }
    spans[j + 1] = cur
  }
  let buf = StringBuilder()
  let mut cursor = 0
  for i = 0; i < spans.length(); i = i + 1 {
    let (s, e, rep) = spans[i]
    if s < cursor || s >= e {
      continue
    }
    for k = cursor; k < s; k = k + 1 {
      buf.write_char(chars[k])
    }
    buf.write_string(rep)
    cursor = e
  }
  for k = cursor; k < chars.length(); k = k + 1 {
    buf.write_char(chars[k])
  }
  buf.to_string()
}

///|
fn is_json_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

///|
/// Check if the token containing `pos` is inside a URL (contains an RFC 3986
/// `<scheme>://` before `pos` within the same non-whitespace/non-quote token,
/// including prefixed log strings like `request=https://example.invalid/lookup/192.0.2.83`).
fn is_inside_url(chars : Array[Char], pos : Int32) -> Bool {
  let mut s = pos
  while s > 0 &&
        !is_json_ws(chars[s - 1]) &&
        chars[s - 1] != '"' &&
        chars[s - 1] != '\'' &&
        chars[s - 1] != '(' &&
        chars[s - 1] != '[' &&
        chars[s - 1] != '{' &&
        chars[s - 1] != '<' {
    s = s - 1
  }
  let mut k = s
  while k + 2 < pos {
    if chars[k] == ':' && chars[k + 1] == '/' && chars[k + 2] == '/' {
      let mut m = k
      while m > s &&
            (
              is_ascii_alnum(chars[m - 1]) ||
              chars[m - 1] == '+' ||
              chars[m - 1] == '-' ||
              chars[m - 1] == '.'
            ) {
        m = m - 1
      }
      if m < k && is_ascii_alpha(chars[m]) {
        return true
      }
    }
    k = k + 1
  }
  false
}

///|
/// Check if the immediately preceding text matches `RFC <digits> ` (e.g. "RFC 9110 ").
fn has_rfc_number_prefix(chars : Array[Char], start : Int32) -> Bool {
  let mut p = start - 1
  if p < 4 || chars[p] != ' ' {
    return false
  }
  p = p - 1
  let mut digits = 0
  while p >= 0 && is_ascii_digit(chars[p]) {
    digits = digits + 1
    p = p - 1
  }
  if digits < 3 || digits > 5 || p < 3 || chars[p] != ' ' {
    return false
  }
  starts_with_ci_at(chars, p - 3, "rfc".to_array())
}

///|
/// Check immediate preceding context before an `a.b.c.d` token.
/// Uses general lexical patterns (non-URL product/version slash, RFC <num>, section/version markers)
/// without maintaining a product-name allowlist.
fn is_benign_dotted_quad(
  chars : Array[Char],
  start : Int32,
  octets : Array[Int32],
) -> Bool {
  // 0.0.0.0 is the RFC 1122 unspecified bind address (non-sensitive placeholder)
  if octets[0] == 0 && octets[1] == 0 && octets[2] == 0 && octets[3] == 0 {
    return true
  }
  // Never exempt IPv4s inside URLs (fixes https://example.invalid/lookup/192.0.2.71)
  if is_inside_url(chars, start) {
    return false
  }
  // General "<Product>/<a.b.c.d>" version syntax outside URLs (e.g. SDK/4.3.2.1, OpenSSL/3.0.12.1)
  if start >= 2 && chars[start - 1] == '/' && is_ascii_alnum(chars[start - 2]) {
    return true
  }
  // General "RFC <number> <section>" reference (e.g. "RFC 9110 5.3.2.1")
  if has_rfc_number_prefix(chars, start) {
    return true
  }
  let prefix_start = if start >= 12 { start - 12 } else { 0 }
  let prefix = to_ascii_lower(chars_slice(chars, prefix_start, start))
  if prefix.has_suffix("v") ||
    prefix.has_suffix("v.") ||
    prefix.has_suffix("version ") ||
    prefix.has_suffix("ver ") ||
    prefix.has_suffix("release ") ||
    prefix.has_suffix("build ") ||
    prefix.has_suffix("section ") ||
    prefix.has_suffix("sec. ") ||
    prefix.has_suffix("clause ") ||
    prefix.has_suffix("appendix ") ||
    prefix.has_suffix("§") ||
    prefix.has_suffix("§ ") {
    return true
  }
  false
}

///|
/// Internal span finder for IPv4 leaks: returns `(start, end, ip_string)`.
fn find_ipv4_spans(chars : Array[Char]) -> Array[(Int32, Int32, String)] {
  let n = chars.length()
  let spans : Array[(Int32, Int32, String)] = []
  let mut i = 0
  while i < n {
    if is_ascii_digit(chars[i]) &&
      (i == 0 || (!is_ascii_digit(chars[i - 1]) && chars[i - 1] != '.')) {
      let start = i
      let octets : Array[Int32] = []
      let mut pos = i
      let mut valid = true
      for part = 0; part < 4; part = part + 1 {
        let mut val = 0
        let mut digits = 0
        while pos < n && is_ascii_digit(chars[pos]) && digits < 4 {
          val = val * 10 + (chars[pos].to_int() - '0'.to_int())
          digits = digits + 1
          pos = pos + 1
        }
        if digits == 0 || digits > 3 || val > 255 {
          valid = false
          break
        }
        octets.push(val)
        if part < 3 {
          if pos >= n || chars[pos] != '.' {
            valid = false
            break
          }
          pos = pos + 1
        }
      }
      if valid &&
        pos < n &&
        (
          is_ascii_digit(chars[pos]) ||
          (chars[pos] == '.' && pos + 1 < n && is_ascii_digit(chars[pos + 1]))
        ) {
        valid = false
      }
      if valid && octets.length() == 4 {
        let is_loopback = octets[0] == 127 &&
          octets[1] == 0 &&
          octets[2] == 0 &&
          octets[3] == 1
        if !is_loopback && !is_benign_dotted_quad(chars, start, octets) {
          spans.push((start, pos, chars_slice(chars, start, pos)))
        }
        i = pos
        continue
      }
    }
    i = i + 1
  }
  spans
}

///|
/// Scan text for real IPv4 addresses while ignoring RFC section numbers & versions.
pub fn find_ipv4_leaks(text : String) -> Array[String] {
  let spans = find_ipv4_spans(text.to_array())
  let out : Array[String] = []
  for i = 0; i < spans.length(); i = i + 1 {
    out.push(spans[i].2)
  }
  out
}

///|
fn is_path_hard_stop(c : Char) -> Bool {
  c == '"' ||
  c == '\'' ||
  c == '`' ||
  c == '\n' ||
  c == '\r' ||
  c == '\t' ||
  c == ',' ||
  c == ';' ||
  c == ')' ||
  c == ']' ||
  c == '}' ||
  c == '<' ||
  c == '>' ||
  c == '|' ||
  c == '。' ||
  c == '，' ||
  c == '；' ||
  c == '）'
}

///|
fn scan_full_path_end(
  chars : Array[Char],
  start : Int32,
  prefix_len : Int32,
) -> Int32 {
  let n = chars.length()
  let mut pos = start + prefix_len
  let mut last_non_space = pos
  while pos < n {
    let c = chars[pos]
    if is_path_hard_stop(c) {
      break
    }
    if c == ' ' {
      let mut look = pos + 1
      let mut has_path_continuation = false
      let mut words_ahead = 0
      while look < n && !is_path_hard_stop(chars[look]) && words_ahead < 4 {
        let lc = chars[look]
        if lc == '\\' || lc == '/' {
          has_path_continuation = true
          break
        }
        if lc == '.' && look + 1 < n && is_ascii_alpha(chars[look + 1]) {
          has_path_continuation = true
          break
        }
        if lc == ' ' {
          words_ahead = words_ahead + 1
        }
        look = look + 1
      }
      if !has_path_continuation {
        break
      }
    } else {
      last_non_space = pos + 1
    }
    pos = pos + 1
  }
  // Strip trailing sentence-ending punctuation (e.g. "Saved C:\Users\Alice\a.csv.")
  while last_non_space > start + prefix_len {
    let tail = chars[last_non_space - 1]
    if tail == '.' || tail == '!' || tail == '?' || tail == ':' {
      last_non_space = last_non_space - 1
    } else {
      break
    }
  }
  last_non_space
}

///|
fn find_local_path_spans(chars : Array[Char]) -> Array[(Int32, Int32, String)] {
  let n = chars.length()
  let hits : Array[(Int32, Int32, String)] = []
  let win_users_bs = ":\\users\\".to_array()
  let win_users_fs = ":/users/".to_array()
  let posix_prefixes : Array[Array[Char]] = [
    "/users/".to_array(),
    "/home/".to_array(),
    "/root/".to_array(),
  ]
  let mut i = 0
  while i < n {
    let mut matched_len = 0
    if is_ascii_alpha(chars[i]) &&
      (i == 0 || !is_ascii_alnum(chars[i - 1])) &&
      (
        starts_with_ci_at(chars, i + 1, win_users_bs) ||
        starts_with_ci_at(chars, i + 1, win_users_fs)
      ) {
      matched_len = 9
    } else {
      for pi = 0; pi < posix_prefixes.length(); pi = pi + 1 {
        let p = posix_prefixes[pi]
        if i > 0 &&
          (
            is_ascii_alnum(chars[i - 1]) ||
            chars[i - 1] == '.' ||
            chars[i - 1] == ':'
          ) {
          continue
        }
        if starts_with_ci_at(chars, i, p) {
          matched_len = p.length()
          break
        }
      }
    }
    if matched_len > 0 {
      let end = scan_full_path_end(chars, i, matched_len)
      hits.push((i, end, chars_slice(chars, i, end)))
      i = if end > i { end } else { i + matched_len }
      continue
    }
    i = i + 1
  }
  hits
}

///|
/// Scan text for full local filesystem path leaks (including paths with spaces).
pub fn find_local_path_leaks(text : String) -> Array[String] {
  let spans = find_local_path_spans(text.to_array())
  let out : Array[String] = []
  for i = 0; i < spans.length(); i = i + 1 {
    out.push(spans[i].2)
  }
  out
}

///|
fn is_placeholder_secret(val : String) -> Bool {
  let v = to_ascii_lower(val.trim().to_owned())
  v == "" ||
  v == "null" ||
  v == "none" ||
  v == "true" ||
  v == "false" ||
  v == "***" ||
  v == "redacted" ||
  v == "[redacted]" ||
  v == "[redacted_secret]" ||
  v == "[redacted_ip]" ||
  v == "[redacted_email]" ||
  v == "[redacted_path]" ||
  v == "<redacted>"
}

///|
fn normalize_key(k : String) -> String {
  to_ascii_lower(k).replace_all(old="-", new="_")
}

///|
fn is_sensitive_key_name(raw_key : String) -> Bool {
  let k = normalize_key(raw_key)
  k == "api_key" ||
  k == "apikey" ||
  k == "x_api_key" ||
  k == "access_token" ||
  k == "refresh_token" ||
  k == "auth_token" ||
  k == "x_auth_token" ||
  k == "id_token" ||
  k == "client_secret" ||
  k == "app_secret" ||
  k == "secret_key" ||
  k == "private_key" ||
  k == "password" ||
  k == "passwd" ||
  k == "authorization" ||
  k == "bearer_token" ||
  k.has_suffix("_api_key") ||
  k.has_suffix("_secret") ||
  k.has_suffix("_token")
}

///|
priv struct StructuredSpan {
  start : Int32
  end : Int32
  key : String
  value : String
  replacement : String
}

///|
priv struct StructuredScanResult {
  spans : Array[StructuredSpan]
  uncertain : Bool
}

///|
priv struct SecretSpan {
  start : Int32
  end : Int32
  label : String
  replacement : String
}

///|
priv struct SecretScanResult {
  spans : Array[SecretSpan]
  uncertain : Bool
}

///|
fn match_json_literal(
  chars : Array[Char],
  pos : Int32,
  lit : Array[Char],
) -> Bool {
  let n = chars.length()
  if pos + lit.length() > n {
    return false
  }
  for i = 0; i < lit.length(); i = i + 1 {
    if chars[pos + i] != lit[i] {
      return false
    }
  }
  let end = pos + lit.length()
  end == n || (!is_ascii_alnum(chars[end]) && chars[end] != '_')
}

///|
/// Recursively parse an RFC 8259 JSON value under a sensitive key.
/// - Strings: redact inner content unless already a safe placeholder.
/// - Numbers: redact the entire numeric token to `"[REDACTED_SECRET]"` so output stays valid JSON.
/// - `true` / `false` / `null`: advance without redacting.
/// - Arrays: recursively scan every element.
/// - Objects: preserve every field key name verbatim and recursively scan only field values.
/// Returns `(next_pos, ok)`. When `ok == false` (unclosed string/array/object, malformed syntax,
/// or excessive nesting depth), callers mark `uncertain = true` and conservatively HOLD.
fn scan_json_value(
  chars : Array[Char],
  start_pos : Int32,
  key : String,
  spans : Array[StructuredSpan],
  depth : Int32,
) -> (Int32, Bool) {
  let n = chars.length()
  if depth > 32 {
    return (n, false)
  }
  let mut p = start_pos
  while p < n && is_json_ws(chars[p]) {
    p = p + 1
  }
  if p >= n {
    return (n, false)
  }
  let c = chars[p]
  // 1. JSON String
  if c == '"' {
    let v_start = p + 1
    let mut v_end = v_start
    while v_end < n && chars[v_end] != '"' {
      if chars[v_end] == '\\' {
        if v_end + 1 < n {
          v_end = v_end + 2
        } else {
          return (n, false)
        }
      } else {
        v_end = v_end + 1
      }
    }
    if v_end >= n {
      return (n, false)
    }
    let val = chars_slice(chars, v_start, v_end)
    if !is_placeholder_secret(val) {
      spans.push({
        start: v_start,
        end: v_end,
        key,
        value: val,
        replacement: "[REDACTED_SECRET]",
      })
    }
    return (v_end + 1, true)
  }
  // 2. JSON Array
  if c == '[' {
    let mut q = p + 1
    while q < n && is_json_ws(chars[q]) {
      q = q + 1
    }
    if q >= n {
      return (n, false)
    }
    if chars[q] == ']' {
      return (q + 1, true)
    }
    while true {
      let (next_q, elem_ok) = scan_json_value(chars, q, key, spans, depth + 1)
      if !elem_ok {
        return (n, false)
      }
      q = next_q
      while q < n && is_json_ws(chars[q]) {
        q = q + 1
      }
      if q >= n {
        return (n, false)
      }
      if chars[q] == ']' {
        return (q + 1, true)
      }
      if chars[q] == ',' {
        q = q + 1
        continue
      }
      return (n, false)
    }
    return (n, false)
  }
  // 3. JSON Object (preserve distinct field keys, recurse only on field values)
  if c == '{' {
    let mut q = p + 1
    while q < n && is_json_ws(chars[q]) {
      q = q + 1
    }
    if q >= n {
      return (n, false)
    }
    if chars[q] == '}' {
      return (q + 1, true)
    }
    while true {
      while q < n && is_json_ws(chars[q]) {
        q = q + 1
      }
      if q >= n || chars[q] != '"' {
        return (n, false)
      }
      let mut fk_end = q + 1
      while fk_end < n && chars[fk_end] != '"' {
        if chars[fk_end] == '\\' {
          if fk_end + 1 < n {
            fk_end = fk_end + 2
          } else {
            return (n, false)
          }
        } else {
          fk_end = fk_end + 1
        }
      }
      if fk_end >= n {
        return (n, false)
      }
      q = fk_end + 1
      while q < n && is_json_ws(chars[q]) {
        q = q + 1
      }
      if q >= n || chars[q] != ':' {
        return (n, false)
      }
      q = q + 1
      let (next_q, val_ok) = scan_json_value(chars, q, key, spans, depth + 1)
      if !val_ok {
        return (n, false)
      }
      q = next_q
      while q < n && is_json_ws(chars[q]) {
        q = q + 1
      }
      if q >= n {
        return (n, false)
      }
      if chars[q] == '}' {
        return (q + 1, true)
      }
      if chars[q] == ',' {
        q = q + 1
        continue
      }
      return (n, false)
    }
    return (n, false)
  }
  // 4. JSON Number (-?\d+(\.\d+)?([eE][+-]?\d+)?)
  if c == '-' || is_ascii_digit(c) {
    let num_start = p
    let mut q = p
    if chars[q] == '-' {
      q = q + 1
      if q >= n || !is_ascii_digit(chars[q]) {
        return (n, false)
      }
    }
    if chars[q] == '0' {
      q = q + 1
      if q < n && is_ascii_digit(chars[q]) {
        return (n, false)
      }
    } else {
      while q < n && is_ascii_digit(chars[q]) {
        q = q + 1
      }
    }
    if q < n && chars[q] == '.' {
      q = q + 1
      if q >= n || !is_ascii_digit(chars[q]) {
        return (n, false)
      }
      while q < n && is_ascii_digit(chars[q]) {
        q = q + 1
      }
    }
    if q < n && (chars[q] == 'e' || chars[q] == 'E') {
      q = q + 1
      if q < n && (chars[q] == '+' || chars[q] == '-') {
        q = q + 1
      }
      if q >= n || !is_ascii_digit(chars[q]) {
        return (n, false)
      }
      while q < n && is_ascii_digit(chars[q]) {
        q = q + 1
      }
    }
    if q < n && (is_ascii_alnum(chars[q]) || chars[q] == '_' || chars[q] == '.') {
      return (n, false)
    }
    let val = chars_slice(chars, num_start, q)
    spans.push({
      start: num_start,
      end: q,
      key,
      value: val,
      replacement: "\"[REDACTED_SECRET]\"",
    })
    return (q, true)
  }
  // 5. JSON boolean / null literals (non-secret placeholders)
  if match_json_literal(chars, p, "true".to_array()) {
    return (p + 4, true)
  }
  if match_json_literal(chars, p, "false".to_array()) {
    return (p + 5, true)
  }
  if match_json_literal(chars, p, "null".to_array()) {
    return (p + 4, true)
  }
  (n, false)
}

///|
fn hex_digit_val(c : Char) -> Int32? {
  if c >= '0' && c <= '9' {
    Some(c.to_int() - '0'.to_int())
  } else if c >= 'a' && c <= 'f' {
    Some(c.to_int() - 'a'.to_int() + 10)
  } else if c >= 'A' && c <= 'F' {
    Some(c.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn parse_hex4(chars : Array[Char], pos : Int32) -> Int32? {
  if pos + 4 > chars.length() {
    return None
  }
  let mut val = 0
  for i = 0; i < 4; i = i + 1 {
    match hex_digit_val(chars[pos + i]) {
      Some(d) => val = (val << 4) | d
      None => return None
    }
  }
  Some(val)
}

///|
/// Decode an RFC 8259 JSON key string starting at `quote_pos` (`chars[quote_pos] == '"'`).
/// Supports all standard escapes including `\uXXXX` (case-insensitive hex) and UTF-16
/// surrogate pairs. Caps raw scan length at 256 chars and decoded length at 64 chars.
/// Returns `(decoded_key, closing_quote_index, ok)`.
fn decode_json_key_string(
  chars : Array[Char],
  quote_pos : Int32,
) -> (String, Int32, Bool) {
  let n = chars.length()
  if quote_pos >= n || chars[quote_pos] != '"' {
    return ("", quote_pos, false)
  }
  let buf = StringBuilder()
  let mut p = quote_pos + 1
  let mut decoded_len = 0
  while p < n && p - (quote_pos + 1) <= 256 {
    let c = chars[p]
    if c == '"' {
      return (buf.to_string(), p, true)
    }
    if c.to_int() < 0x20 {
      return ("", p, false)
    }
    if c == '\\' {
      if p + 1 >= n {
        return ("", p, false)
      }
      let esc = chars[p + 1]
      match esc {
        '"' => {
          buf.write_char('"')
          p = p + 2
        }
        '\\' => {
          buf.write_char('\\')
          p = p + 2
        }
        '/' => {
          buf.write_char('/')
          p = p + 2
        }
        'b' => {
          buf.write_char('\u{08}')
          p = p + 2
        }
        'f' => {
          buf.write_char('\u{0C}')
          p = p + 2
        }
        'n' => {
          buf.write_char('\n')
          p = p + 2
        }
        'r' => {
          buf.write_char('\r')
          p = p + 2
        }
        't' => {
          buf.write_char('\t')
          p = p + 2
        }
        'u' =>
          match parse_hex4(chars, p + 2) {
            Some(u1) =>
              if u1 >= 0xD800 && u1 <= 0xDBFF {
                if p + 11 < n && chars[p + 6] == '\\' && chars[p + 7] == 'u' {
                  match parse_hex4(chars, p + 8) {
                    Some(u2) =>
                      if u2 >= 0xDC00 && u2 <= 0xDFFF {
                        let cp = 0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00)
                        buf.write_char(Int32::unsafe_to_char(cp))
                        p = p + 12
                      } else {
                        return ("", p, false)
                      }
                    None => return ("", p, false)
                  }
                } else {
                  return ("", p, false)
                }
              } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
                return ("", p, false)
              } else {
                buf.write_char(Int32::unsafe_to_char(u1))
                p = p + 6
              }
            None => return ("", p, false)
          }
        _ => return ("", p, false)
      }
    } else {
      buf.write_char(c)
      p = p + 1
    }
    decoded_len = decoded_len + 1
    if decoded_len > 64 {
      return ("", p, false)
    }
  }
  ("", p, false)
}

///|
fn is_eq_clause_stop(c : Char) -> Bool {
  c == '\n' ||
  c == '\r' ||
  c == '&' ||
  c == ';' ||
  c == ',' ||
  c == ')' ||
  c == '}' ||
  c == '#'
}

///|
/// Return true when an unquoted candidate value has structural traits of a secret/token
/// (length >= 8, digit, uppercase ASCII, non-ASCII, or token punctuation) rather than a
/// short lowercase prose word.
fn looks_like_secret_token(val : String) -> Bool {
  if val.length() >= 8 {
    return true
  }
  let chars = val.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if (c >= '0' && c <= '9') ||
      (c >= 'A' && c <= 'Z') ||
      c.to_int() > 0x7F ||
      c == '_' ||
      c == '-' ||
      c == '.' ||
      c == '/' ||
      c == '+' ||
      c == ':' ||
      c == '@' ||
      c == '!' ||
      c == '$' ||
      c == '%' ||
      c == '^' ||
      c == '*' ||
      c == '~' {
      return true
    }
  }
  false
}

///|
fn has_preceding_word_on_line(chars : Array[Char], k_start : Int32) -> Bool {
  let mut p = k_start
  let mut saw_ws = false
  while p > 0 && (chars[p - 1] == ' ' || chars[p - 1] == '\t') {
    saw_ws = true
    p = p - 1
  }
  saw_ws && p > 0 && is_ascii_alpha(chars[p - 1])
}

///|
fn has_following_word_on_line(chars : Array[Char], pos : Int32) -> Bool {
  let n = chars.length()
  let mut p = pos
  let mut saw_ws = false
  while p < n && (chars[p] == ' ' || chars[p] == '\t') {
    saw_ws = true
    p = p + 1
  }
  saw_ws && p < n && is_ascii_alpha(chars[p])
}

///|
/// Unified structured secret scanner for JSON (recursive values), HTTP headers, and query params.
/// Shares a single parse pass for span detection, redaction, and uncertain-boundary signaling.
fn scan_structured_secrets(chars : Array[Char]) -> StructuredScanResult {
  let n = chars.length()
  let found : Array[StructuredSpan] = []
  let mut uncertain = false
  let mut i = 0
  while i < n {
    // Pattern A: JSON quoted key "key" <ws> : <ws> <json_value> (with RFC 8259 key decoding)
    if chars[i] == '"' {
      let (key, k_end, key_ok) = decode_json_key_string(chars, i)
      if key_ok && k_end < n && is_sensitive_key_name(key) {
        let mut p = k_end + 1
        while p < n && is_json_ws(chars[p]) {
          p = p + 1
        }
        if p < n && chars[p] == ':' {
          p = p + 1
          while p < n && is_json_ws(chars[p]) {
            p = p + 1
          }
          let val_spans : Array[StructuredSpan] = []
          let (next_pos, ok) = scan_json_value(chars, p, key, val_spans, 0)
          if ok {
            for vi = 0; vi < val_spans.length(); vi = vi + 1 {
              found.push(val_spans[vi])
            }
            i = next_pos
            continue
          } else {
            // Unclosed string/array/object or malformed JSON value under sensitive key:
            // mark uncertain so audit/CLI enforces conservative HOLD and refuses to write.
            uncertain = true
            if p < n {
              found.push({
                start: p,
                end: n,
                key,
                value: chars_slice(chars, p, n),
                replacement: "[REDACTED_SECRET]",
              })
            }
            i = n
            continue
          }
        }
      }
    }

    // Pattern B: Unquoted key=value or Header: value
    if is_ascii_alpha(chars[i]) &&
      (
        i == 0 ||
        (
          !is_ascii_alnum(chars[i - 1]) &&
          chars[i - 1] != '_' &&
          chars[i - 1] != '-'
        )
      ) {
      let k_start = i
      let mut k_end = i
      while k_end < n &&
            (
              is_ascii_alnum(chars[k_end]) ||
              chars[k_end] == '_' ||
              chars[k_end] == '-'
            ) &&
            k_end - k_start < 40 {
        k_end = k_end + 1
      }
      let key = chars_slice(chars, k_start, k_end)
      if is_sensitive_key_name(key) && k_end < n {
        let mut p = k_end
        while p < n && chars[p] == ' ' {
          p = p + 1
        }
        let ws_before_sep = p > k_end
        if p < n && (chars[p] == '=' || chars[p] == ':') {
          let sep = chars[p]
          p = p + 1
          let after_sep_pos = p
          while p < n && (chars[p] == ' ' || chars[p] == '\t') {
            p = p + 1
          }
          let ws_after_sep = p > after_sep_pos
          let quoted = p < n && (chars[p] == '"' || chars[p] == '\'')
          // Truly empty value at EOL or clause delimiter (e.g. "password=", "password=   ", "api_key=\t")
          if sep == '=' && !quoted && (p >= n || is_eq_clause_stop(chars[p])) {
            i = p
            continue
          }
          let qchar = if quoted { chars[p] } else { ' ' }
          if quoted {
            p = p + 1
          }
          let v_start = p
          while p < n {
            let c = chars[p]
            if quoted {
              if c == qchar || c == '\n' {
                break
              }
            } else if sep == '=' {
              if c == '&' ||
                c == ' ' ||
                c == '\t' ||
                c == '\n' ||
                c == '\r' ||
                c == '"' ||
                c == '\'' ||
                c == '#' ||
                c == ')' ||
                c == ',' ||
                c == ';' ||
                c == '}' {
                break
              }
            } else if c == '\n' ||
              c == '\r' ||
              c == ',' ||
              c == ';' ||
              c == '"' ||
              c == '\'' ||
              c == '}' {
              break
            }
            p = p + 1
          }
          let val = chars_slice(chars, v_start, p).trim().to_owned()
          if val.length() >= 1 && !is_placeholder_secret(val) {
            let is_url_query = k_start > 0 &&
              (chars[k_start - 1] == '?' || chars[k_start - 1] == '&')
            let rep_s = if is_url_query { v_start } else { k_start }
            let rep_e = if quoted && p < n { p + 1 } else { p }
            if sep == '=' && !ws_before_sep && ws_after_sep && !quoted {
              let mut after_q = p
              while after_q < n &&
                    (chars[after_q] == ' ' || chars[after_q] == '\t') {
                after_q = after_q + 1
              }
              let is_sole_value = after_q >= n ||
                is_eq_clause_stop(chars[after_q])
              if is_sole_value ||
                looks_like_secret_token(val) ||
                !has_preceding_word_on_line(chars, k_start) {
                found.push({
                  start: rep_s,
                  end: rep_e,
                  key,
                  value: val,
                  replacement: "[REDACTED_SECRET]",
                })
              } else if has_following_word_on_line(chars, p) &&
                val.length() <= 3 {
                // Embedded empty prose assignment (e.g. "Set api_key= in this example."): preserve
                ()
              } else {
                // Ambiguous mid-sentence lowercase candidate: conservatively HOLD and refuse write
                uncertain = true
                found.push({
                  start: rep_s,
                  end: rep_e,
                  key,
                  value: val,
                  replacement: "[REDACTED_SECRET]",
                })
              }
            } else {
              found.push({
                start: rep_s,
                end: rep_e,
                key,
                value: val,
                replacement: "[REDACTED_SECRET]",
              })
            }
          }
          i = if p > i { p } else { i + 1 }
          continue
        }
      }
    }
    i = i + 1
  }
  { spans: found, uncertain, }
}

///|
/// Extract structured secret `(key, value)` pairs from JSON, HTTP headers, and query params.
pub fn find_structured_secrets(text : String) -> Array[(String, String)] {
  let res = scan_structured_secrets(text.to_array())
  let out : Array[(String, String)] = []
  for i = 0; i < res.spans.length(); i = i + 1 {
    out.push((res.spans[i].key, res.spans[i].value))
  }
  out
}

///|
/// Check if character continues a secret token (alnum, _, -, or '.' if followed by alnum).
fn is_secret_token_char(chars : Array[Char], pos : Int32) -> Bool {
  let c = chars[pos]
  if is_ascii_alnum(c) || c == '_' || c == '-' {
    return true
  }
  if c == '.' && pos + 1 < chars.length() && is_ascii_alnum(chars[pos + 1]) {
    return true
  }
  false
}

///|
/// Return true only when "Bearer <word>" is clearly RFC 6750 protocol prose
/// (e.g. "The Bearer authentication scheme is documented." or "Uses Bearer token headers."),
/// never when it appears at the start of a log snippet, after ':'/'='/quotes, or with an
/// arbitrary lowercase word (e.g. "Bearer toycredential expired").
fn is_rfc_bearer_prose(
  chars : Array[Char],
  bearer_start : Int32,
  sep_char : Char,
  tok : String,
  tok_end : Int32,
) -> Bool {
  if sep_char != ' ' {
    return false
  }
  if bearer_start < 2 ||
    chars[bearer_start - 1] != ' ' ||
    !is_ascii_alpha(chars[bearer_start - 2]) {
    return false
  }
  let n = chars.length()
  if !(tok_end + 1 < n &&
    chars[tok_end] == ' ' &&
    is_ascii_alpha(chars[tok_end + 1])) {
    return false
  }
  let lower = to_ascii_lower(tok)
  lower == "authentication" ||
  lower == "authorization" ||
  lower == "token" ||
  lower == "tokens" ||
  lower == "scheme" ||
  lower == "header" ||
  lower == "headers"
}

///|
/// Single unified secret scanner shared across scanning, redaction, and uncertainty gating.
/// Covers PEM private keys, structured JSON/Header/Query secrets, Bearer tokens, and prefixed keys.
fn scan_secrets_unified(chars : Array[Char]) -> SecretScanResult {
  let n = chars.length()
  let spans : Array[SecretSpan] = []
  let mut uncertain = false

  // 1. Full PEM private key blocks
  let pem_begin = "-----BEGIN ".to_array()
  let pem_end_marker = "PRIVATE KEY-----".to_array()
  let mut i = 0
  while i < n {
    if starts_with_ci_at(chars, i, pem_begin) {
      let mut p = i + pem_begin.length()
      let mut found_end = -1
      while p < n {
        if starts_with_ci_at(chars, p, "-----END ".to_array()) {
          let mut q = p + 9
          while q < n && chars[q] != '\n' {
            if starts_with_ci_at(chars, q, pem_end_marker) {
              found_end = q + pem_end_marker.length()
              break
            }
            q = q + 1
          }
          if found_end > 0 {
            break
          }
        }
        p = p + 1
      }
      if found_end > 0 {
        spans.push({
          start: i,
          end: found_end,
          label: "PEM_PRIVATE_KEY",
          replacement: "[REDACTED_SECRET]",
        })
        i = found_end
        continue
      } else {
        // Truncated PEM private key without END marker: mark uncertain & cover remainder
        let mut q = i
        while q < n && chars[q] != '\n' {
          q = q + 1
        }
        if contains_ci(chars_slice(chars, i, q), "PRIVATE KEY-----") {
          uncertain = true
          spans.push({
            start: i,
            end: n,
            label: "PEM_PRIVATE_KEY_TRUNCATED",
            replacement: "[REDACTED_SECRET]",
          })
          i = n
          continue
        }
      }
    }
    i = i + 1
  }

  // 2. Structured JSON / Header / Query secrets (shared parse + uncertainty)
  let struct_res = scan_structured_secrets(chars)
  if struct_res.uncertain {
    uncertain = true
  }
  for si = 0; si < struct_res.spans.length(); si = si + 1 {
    let sp = struct_res.spans[si]
    spans.push({
      start: sp.start,
      end: sp.end,
      label: "structured:" + sp.key,
      replacement: sp.replacement,
    })
  }

  // 3. Standalone "Bearer <token>" (supports space or tab, outside already-captured spans)
  let bearer_word = "bearer".to_array()
  i = 0
  while i < n {
    if (i == 0 || !is_ascii_alnum(chars[i - 1])) &&
      starts_with_ci_at(chars, i, bearer_word) &&
      i + bearer_word.length() < n &&
      (
        chars[i + bearer_word.length()] == ' ' ||
        chars[i + bearer_word.length()] == '\t'
      ) {
      let sep_char = chars[i + bearer_word.length()]
      let mut p = i + bearer_word.length()
      while p < n && (chars[p] == ' ' || chars[p] == '\t') {
        p = p + 1
      }
      let t_start = p
      while p < n && is_secret_token_char(chars, p) {
        p = p + 1
      }
      let tok = chars_slice(chars, t_start, p)
      let is_prose_desc = is_rfc_bearer_prose(chars, i, sep_char, tok, p)
      if tok.length() >= 4 && !is_placeholder_secret(tok) && !is_prose_desc {
        let mut covered = false
        for si = 0; si < spans.length(); si = si + 1 {
          if i >= spans[si].start && p <= spans[si].end {
            covered = true
            break
          }
        }
        if !covered {
          spans.push({
            start: i,
            end: p,
            label: "Bearer",
            replacement: "[REDACTED_SECRET]",
          })
        }
      }
      i = p
      continue
    }
    i = i + 1
  }

  // 4. Prefixed API keys (sk-, ghp_, gho_, ghu_, AIzaSy, xoxb-, xoxp-)
  let prefixes : Array[Array[Char]] = [
    "sk-".to_array(),
    "ghp_".to_array(),
    "gho_".to_array(),
    "ghu_".to_array(),
    "AIzaSy".to_array(),
    "xoxb-".to_array(),
    "xoxp-".to_array(),
  ]
  i = 0
  while i < n {
    if i > 0 &&
      (
        is_ascii_alnum(chars[i - 1]) ||
        chars[i - 1] == '_' ||
        chars[i - 1] == '-'
      ) {
      i = i + 1
      continue
    }
    let mut matched = false
    for pi = 0; pi < prefixes.length(); pi = pi + 1 {
      let pref = prefixes[pi]
      if starts_with_ci_at(chars, i, pref) {
        let mut end = i + pref.length()
        while end < n && is_secret_token_char(chars, end) {
          end = end + 1
        }
        let full_tok = chars_slice(chars, i, end)
        let lower_tok = to_ascii_lower(full_tok)
        let is_benign_pkg = lower_tok == "sk-learn" || lower_tok == "sk-image"
        if !is_benign_pkg && end - i >= pref.length() + 4 {
          let mut covered = false
          for si = 0; si < spans.length(); si = si + 1 {
            if i >= spans[si].start && end <= spans[si].end {
              covered = true
              break
            }
          }
          if !covered {
            spans.push({
              start: i,
              end,
              label: chars_slice(chars, i, i + pref.length()) + "***",
              replacement: "[REDACTED_SECRET]",
            })
          }
        }
        i = end
        matched = true
        break
      }
    }
    if !matched {
      i = i + 1
    }
  }
  { spans, uncertain, }
}

///|
/// Scan text for prefix-based secrets, Bearer tokens, PEM private keys, and structured secrets.
pub fn find_secret_leaks(text : String) -> Array[String] {
  let res = scan_secrets_unified(text.to_array())
  let out : Array[String] = []
  for i = 0; i < res.spans.length(); i = i + 1 {
    out.push(res.spans[i].label)
  }
  out
}

///|
fn is_email_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '.' ||
  c == '_' ||
  c == '-' ||
  c == '+'
}

///|
fn find_email_spans(
  chars : Array[Char],
  allowed_domains : Array[String],
) -> Array[(Int32, Int32, String)] {
  let n = chars.length()
  let hits : Array[(Int32, Int32, String)] = []
  for i = 1; i < n - 3; i = i + 1 {
    if chars[i] == '@' {
      let mut left = i - 1
      while left >= 0 && is_email_char(chars[left]) {
        left = left - 1
      }
      left = left + 1
      let mut right = i + 1
      let mut has_dot = false
      while right < n && is_email_char(chars[right]) {
        if chars[right] == '.' {
          has_dot = true
        }
        right = right + 1
      }
      if left < i && right > i + 3 && has_dot {
        let domain = to_ascii_lower(chars_slice(chars, i + 1, right))
        let mut allowed = false
        for ai = 0; ai < allowed_domains.length(); ai = ai + 1 {
          let ad = to_ascii_lower(allowed_domains[ai])
          if domain == ad || domain.has_suffix("." + ad) {
            allowed = true
            break
          }
        }
        if !allowed {
          hits.push((left, right, chars_slice(chars, left, right)))
        }
      }
    }
  }
  hits
}

///|
/// Default safe email allowlist containing only RFC 2606 reserved example domains.
/// Real organization domains (e.g. `ietf.org`, `w3.org`) are NEVER exempted by default
/// and require explicit caller opt-in via `allowed_domains~`.
fn default_allowed_email_domains() -> Array[String] {
  ["example.com", "example.org", "example.net"]
}

///|
/// Scan text for email addresses while allowing explicitly whitelisted domains.
/// Defaults to RFC 2606 reserved example domains only (`example.com`, `example.org`, `example.net`).
pub fn find_email_leaks(
  text : String,
  allowed_domains~ : Array[String] = default_allowed_email_domains(),
) -> Array[String] {
  let spans = find_email_spans(text.to_array(), allowed_domains)
  let out : Array[String] = []
  for i = 0; i < spans.length(); i = i + 1 {
    out.push(spans[i].2)
  }
  out
}

///|
fn has_truncation_marker_lower(lower : String) -> Bool {
  lower.contains("[...truncated") ||
  lower.contains("...truncated") ||
  lower.contains("[truncated]") ||
  lower.contains("content truncated")
}

///|
/// Detect content truncation markers (e.g. `[...truncated at 7500 chars...]`).
pub fn has_truncation_marker(text : String) -> Bool {
  has_truncation_marker_lower(to_ascii_lower(text))
}

///|
fn has_nav_chrome_lower(lower : String) -> Bool {
  let head = if lower.length() > 400 { lower[0:400].to_owned() } else { lower }
  head.contains("skip to main content") ||
  head.contains("toggle navigation") ||
  head.contains("skip to content")
}

///|
/// Detect common navigation chrome / sidebar pollution in extracted web text.
pub fn has_nav_chrome_pollution(text : String) -> Bool {
  let head = if text.length() > 400 { text[0:400].to_owned() } else { text }
  has_nav_chrome_lower(to_ascii_lower(head))
}

///|
fn is_spa_or_challenge_shell_lower(lower : String) -> Bool {
  lower.contains("enable javascript and cookies to continue") ||
  lower.contains("just a moment...") ||
  lower.contains("you need to enable javascript to run this app")
}

///|
/// Detect JS-challenge / empty SPA shell responses mislabeled as full documents.
pub fn is_spa_or_challenge_shell(text : String) -> Bool {
  is_spa_or_challenge_shell_lower(to_ascii_lower(text))
}

///|
/// Detect artificial multi-turn "coaching" phrases where an agent prompts the user
/// to ask scripted follow-ups to pad turn counts.
pub fn find_coaching_phrases(text : String) -> Array[String] {
  let lower = to_ascii_lower(text)
  let phrases = [
    "还差最后一句收尾", "你可以问我一句", "第 1/4 轮已完成",
    "第 2/4 轮已完成", "第 3/4 轮已完成", "继续追问下一句就行",
    "发下一条轨迹", "ask me this next", "turn 1/4 complete", "turn 2/4 complete",
    "turn 3/4 complete",
  ]
  let hits : Array[String] = []
  for i = 0; i < phrases.length(); i = i + 1 {
    if lower.contains(phrases[i]) {
      hits.push(phrases[i])
    }
  }
  hits
}

///|
/// Span-based, idempotent, context-aware redactor:
/// masks full local paths (including spaces), secrets (PEM/Bearer/prefixed/JSON/Header/Query),
/// real IPv4 addresses (preserving identical RFC section numbers in the same string),
/// and emails (exempting only RFC 2606 example domains by default unless `allowed_domains~` is provided).
pub fn redact_sensitive(
  text : String,
  allowed_domains~ : Array[String] = default_allowed_email_domains(),
) -> String {
  let chars = text.to_array()
  let all_spans : Array[(Int32, Int32, String)] = []

  // 1. Local paths
  let path_spans = find_local_path_spans(chars)
  for i = 0; i < path_spans.length(); i = i + 1 {
    all_spans.push((path_spans[i].0, path_spans[i].1, "[REDACTED_PATH]"))
  }

  // 2. All secrets (PEM, structured JSON/Header/Query, Bearer, prefixed keys)
  let secret_res = scan_secrets_unified(chars)
  for i = 0; i < secret_res.spans.length(); i = i + 1 {
    let sp = secret_res.spans[i]
    all_spans.push((sp.start, sp.end, sp.replacement))
  }

  // 3. Real IPv4 spans (preserves adjacent RFC Section numbers!)
  let ip_spans = find_ipv4_spans(chars)
  for i = 0; i < ip_spans.length(); i = i + 1 {
    all_spans.push((ip_spans[i].0, ip_spans[i].1, "[REDACTED_IP]"))
  }

  // 4. Emails (only caller-provided or RFC 2606 default example domains are preserved)
  let email_spans = find_email_spans(chars, allowed_domains)
  for i = 0; i < email_spans.length(); i = i + 1 {
    all_spans.push((email_spans[i].0, email_spans[i].1, "[REDACTED_EMAIL]"))
  }

  apply_spans(chars, all_spans)
}

///|
/// Extract lowercase hostname from an HTTP/HTTPS URL (strips scheme, port, and path).
pub fn extract_host(url : String) -> String {
  let lower = to_ascii_lower(url.trim().to_owned())
  let chars = lower.to_array()
  let n = chars.length()
  let mut start = 0
  for i = 0; i + 2 < n; i = i + 1 {
    if chars[i] == ':' && chars[i + 1] == '/' && chars[i + 2] == '/' {
      start = i + 3
      break
    }
  }
  let mut end = start
  while end < n &&
        chars[end] != '/' &&
        chars[end] != '?' &&
        chars[end] != '#' &&
        chars[end] != ':' {
    end = end + 1
  }
  chars_slice(chars, start, end)
}

///|
/// Single-pass clean-identifier privacy check equivalent to:
///   `redact_sensitive(text) == text && !has_uncertain_redaction(text)`
/// Avoids double `to_array()` and avoids constructing redacted output on clean strings.
pub fn is_clean_identifier(
  text : String,
  allowed_domains~ : Array[String] = default_allowed_email_domains(),
) -> Bool {
  if text == "" {
    return true
  }
  let chars = text.to_array()
  let secret_res = scan_secrets_unified(chars)
  if secret_res.uncertain {
    return false
  }
  let has_any = secret_res.spans.length() > 0 ||
    find_local_path_spans(chars).length() > 0 ||
    find_ipv4_spans(chars).length() > 0 ||
    find_email_spans(chars, allowed_domains).length() > 0
  if !has_any {
    return true
  }
  // Rare hit path: compare against exact redacted output to preserve literal-placeholder idempotence.
  redact_sensitive(text, allowed_domains~) == text
}

///|
/// Return true when text contains a sensitive construct whose end boundary cannot be
/// determined reliably (e.g. truncated PEM private key without END marker, or an
/// unclosed/malformed JSON string, array, or object under a sensitive key).
/// Shares the exact unified parse pass with scanning and redaction.
pub fn has_uncertain_redaction(text : String) -> Bool {
  scan_secrets_unified(text.to_array()).uncertain
}
