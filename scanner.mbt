///|
/// Exact UTF-8 byte length of a MoonBit String (handles ASCII, CJK, and surrogate pairs).
pub fn utf8_byte_len(s : String) -> Int32 {
  let chars = s.to_array()
  let mut bytes = 0
  for i = 0; i < chars.length(); i = i + 1 {
    let cp = chars[i].to_int()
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
  let chars = s.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    let cp = chars[i].to_int().to_uint64()
    hash = (hash ^ (cp & 0xFFUL)) * prime
    if cp > 0xFFUL {
      hash = (hash ^ ((cp >> 8) & 0xFFUL)) * prime
    }
    if cp > 0xFFFFUL {
      hash = (hash ^ ((cp >> 16) & 0xFFUL)) * prime
    }
  }
  let hex_chars = "0123456789abcdef".to_array()
  let buf = StringBuilder()
  for shift = 60; shift >= 0; shift = shift - 4 {
    let nibble = ((hash >> shift) & 0xFUL).to_int()
    buf.write_char(hex_chars[nibble])
  }
  buf.to_string()
}

///|
/// Helper: ASCII lowercase conversion for case-insensitive matching.
fn to_ascii_lower(s : String) -> String {
  let chars = s.to_array()
  let buf = StringBuilder()
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if c >= 'A' && c <= 'Z' {
      buf.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
/// Helper: check if `haystack` contains `needle` (case-insensitive for ASCII).
fn contains_ci(haystack : String, needle : String) -> Bool {
  to_ascii_lower(haystack).contains(to_ascii_lower(needle))
}

///|
/// Helper: slice Char array [start, end) into String.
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
/// Check if the preceding context before an `a.b.c.d` token indicates an RFC section
/// number or software version string (e.g. "Section 5.3.2.1", "RFC 9110 5.3.2.1",
/// "Chrome/132.0.6793.0", "v1.2.3.4") rather than a real IPv4 address.
fn is_benign_dotted_quad(
  chars : Array[Char],
  start : Int32,
  octets : Array[Int32],
) -> Bool {
  let prefix_start = if start >= 24 { start - 24 } else { 0 }
  let prefix = to_ascii_lower(chars_slice(chars, prefix_start, start))
  // Version prefixes immediately preceding the number
  if prefix.has_suffix("v") ||
    prefix.has_suffix("v.") ||
    prefix.has_suffix("chrome/") ||
    prefix.has_suffix("chromium/") ||
    prefix.has_suffix("version ") ||
    prefix.has_suffix("ver ") ||
    prefix.has_suffix("release ") ||
    prefix.has_suffix("build ") {
    return true
  }
  // RFC / spec section references
  if prefix.contains("section ") ||
    prefix.contains("sec. ") ||
    prefix.contains("clause ") ||
    prefix.contains("appendix ") ||
    prefix.contains("rfc ") ||
    prefix.contains("§") {
    return true
  }
  // Leading 0 in first octet (e.g. 0.1.2.3 version) or all-small RFC outline numbers
  if octets[0] == 0 {
    return true
  }
  false
}

///|
/// Scan text for real IPv4 addresses while ignoring RFC section numbers & versions.
/// Returns all detected IPv4 strings.
pub fn find_ipv4_leaks(text : String) -> Array[String] {
  let chars = text.to_array()
  let n = chars.length()
  let leaks : Array[String] = []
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
      // Ensure not followed by another dot+digit (e.g. 1.2.3.4.5 OID)
      if valid &&
        pos < n &&
        (
          is_ascii_digit(chars[pos]) ||
          (chars[pos] == '.' && pos + 1 < n && is_ascii_digit(chars[pos + 1]))
        ) {
        valid = false
      }
      if valid && octets.length() == 4 {
        // Ignore loopback 127.0.0.1 and documentation/example 0.0.0.0
        let is_loopback = octets[0] == 127 &&
          octets[1] == 0 &&
          octets[2] == 0 &&
          octets[3] == 1
        if !is_loopback && !is_benign_dotted_quad(chars, start, octets) {
          leaks.push(chars_slice(chars, start, pos))
        }
        i = pos
        continue
      }
    }
    i = i + 1
  }
  leaks
}

///|
/// Scan text for local filesystem path leaks (Windows / macOS / Linux home paths).
pub fn find_local_path_leaks(text : String) -> Array[String] {
  let patterns = [
    "C:\\Users\\", "D:\\Users\\", "C:/Users/", "D:/Users/", "/Users/", "/home/",
  ]
  let hits : Array[String] = []
  for i = 0; i < patterns.length(); i = i + 1 {
    let pat = patterns[i]
    if contains_ci(text, pat) {
      hits.push(pat)
    }
  }
  hits
}

///|
/// Scan text for common secret / API key / token leaks.
pub fn find_secret_leaks(text : String) -> Array[String] {
  let prefixes = ["sk-", "ghp_", "gho_", "ghu_", "AIzaSy", "xoxb-", "xoxp-"]
  let hits : Array[String] = []
  for i = 0; i < prefixes.length(); i = i + 1 {
    let p = prefixes[i]
    if text.contains(p) {
      hits.push(p + "***")
    }
  }
  if text.contains("-----BEGIN PRIVATE KEY-----") ||
    text.contains("-----BEGIN RSA PRIVATE KEY-----") ||
    text.contains("-----BEGIN EC PRIVATE KEY-----") {
    hits.push("PEM_PRIVATE_KEY")
  }
  if contains_ci(text, "Authorization: Bearer ") {
    hits.push("Authorization: Bearer ***")
  }
  hits
}

///|
/// Helper: check if a char is valid inside an email local-part or domain label.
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
/// Scan text for email addresses while allowing explicitly whitelisted public domains
/// (e.g. "ietf.org", "w3.org", "example.com" for public RFC author contacts).
pub fn find_email_leaks(
  text : String,
  allowed_domains~ : Array[String] = [
    "example.com", "example.org", "ietf.org", "w3.org",
  ],
) -> Array[String] {
  let chars = text.to_array()
  let n = chars.length()
  let hits : Array[String] = []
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
          hits.push(chars_slice(chars, left, right))
        }
      }
    }
  }
  hits
}

///|
/// Detect content truncation markers (e.g. `[...truncated at 7500 chars...]`).
pub fn has_truncation_marker(text : String) -> Bool {
  contains_ci(text, "[...truncated") ||
  contains_ci(text, "...truncated") ||
  contains_ci(text, "[truncated]") ||
  contains_ci(text, "content truncated")
}

///|
/// Detect common navigation chrome / sidebar pollution in extracted web text.
pub fn has_nav_chrome_pollution(text : String) -> Bool {
  let head_len = if text.length() > 400 { 400 } else { text.length() }
  let head = chars_slice(text.to_array(), 0, head_len)
  contains_ci(head, "Skip to main content") ||
  contains_ci(head, "Toggle navigation") ||
  contains_ci(head, "Skip to content")
}

///|
/// Detect JS-challenge / empty SPA shell responses mislabeled as full documents.
pub fn is_spa_or_challenge_shell(text : String) -> Bool {
  contains_ci(text, "Enable JavaScript and cookies to continue") ||
  contains_ci(text, "Just a moment...") ||
  contains_ci(text, "You need to enable JavaScript to run this app")
}

///|
/// Detect artificial multi-turn "coaching" phrases where an agent prompts the user
/// to ask scripted follow-ups to pad turn counts.
pub fn find_coaching_phrases(text : String) -> Array[String] {
  let phrases = [
    "还差最后一句收尾", "你可以问我一句", "第 1/4 轮已完成",
    "第 2/4 轮已完成", "第 3/4 轮已完成", "继续追问下一句就行",
    "发下一条轨迹", "ask me this next", "turn 1/4 complete", "turn 2/4 complete",
    "turn 3/4 complete",
  ]
  let hits : Array[String] = []
  for i = 0; i < phrases.length(); i = i + 1 {
    if contains_ci(text, phrases[i]) {
      hits.push(phrases[i])
    }
  }
  hits
}

///|
/// Context-aware redactor: masks real IPv4 leaks, private emails, and local paths
/// while preserving RFC section numbers, software versions, and public doc emails.
pub fn redact_sensitive(text : String) -> String {
  let leaks = find_ipv4_leaks(text)
  let mut out = text
  for i = 0; i < leaks.length(); i = i + 1 {
    out = out.replace_all(old=leaks[i], new="[REDACTED_IP]")
  }
  let emails = find_email_leaks(out)
  for i = 0; i < emails.length(); i = i + 1 {
    out = out.replace_all(old=emails[i], new="[REDACTED_EMAIL]")
  }
  out = out.replace_all(old="C:\\Users\\", new="[REDACTED_PATH]\\")
  out = out.replace_all(old="C:/Users/", new="[REDACTED_PATH]/")
  out = out.replace_all(old="/Users/", new="[REDACTED_PATH]/")
  out = out.replace_all(old="/home/", new="[REDACTED_PATH]/")
  out
}

///|
/// Extract lowercase hostname from an HTTP/HTTPS URL (strips scheme, port, and path).
pub fn extract_host(url : String) -> String {
  let lower = to_ascii_lower(url.trim().to_owned())
  let chars = lower.to_array()
  let n = chars.length()
  let mut start = 0
  // Skip scheme:// if present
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
