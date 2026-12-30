///|
/// Pure MoonBit offline adapter for `guo-dong-123/moon-trace@0.1.3` JSON/JSONL exports.
/// - Strictly read-only: never writes back raw exports.
/// - Preserves JSON key-value context for `metadata` and unknown extension subtrees
///   by reusing `trajectlint` core sensitive-key grammar (`scan_secrets_unified`).
/// - Rejects empty input, unknown/missing status, missing start_time_ms, malformed
///   `error_message`/`events`, unknown extension fields, multi-root, and duplicate
///   `trace_id` from ever receiving `publishable: true`.
/// - Marks `Running`, missing `end_time_ms`, and `Skipped` explicitly and blocks
///   unattended publishing (`publishable: false`).
/// - Verifies real bijective scoped-ID mapping `(trace_idx, trace_id, span_id) <-> scoped_id`
///   without hardcoded zero counters.
/// - Never fabricates answer-level citations from `parent_id`, span order, or `output`.
/// - Provides explicit `audit_moon_trace_with_sidecar(trace_jsonl, sidecar_json)` binding
///   real Trace spans to sidecar claims/citations.
/// - Never echoes raw `trace_id`, `span_id`, `claim_id`, metadata keys, or secret values.

///|
#derive(Eq)
pub(all) struct MoonTraceFinding {
  rule_id : String
  severity : String
  trace_idx : Int32
  location : String
  message : String
}

///|
#derive(Eq)
pub(all) struct MoonTraceEvent {
  timestamp_ms : Int64?
  name : String
  raw_json : Json
}

///|
#derive(Eq)
pub(all) struct MoonTraceSpan {
  map_key : String
  id : String
  scoped_id : String
  trace_id : String
  parent_id : String
  name : String
  kind : String // "root" | "tool" | "generic"
  start_time_ms : Int64?
  end_time_ms : Int64?
  duration_ms : Int64?
  status : String
  input_json : Json?
  output_json : Json?
  error_message_json : Json?
  metadata_json : Json?
  events_raw : Array[Json]
  events_malformed : Bool
  error_message_malformed : Bool
  extension_fields : Array[(String, Json)]
}

///|
#derive(Eq)
pub(all) struct MoonTraceRecord {
  trace_idx : Int32
  id : String
  root_span_id : String
  start_time_ms : Int64?
  end_time_ms : Int64?
  spans : Array[MoonTraceSpan]
  dup_span_keys : Int32
  extension_fields : Array[(String, Json)]
}

///|
pub(all) struct MoonTracePrivacyStats {
  mut strings_scanned : Int32
  mut utf8_bytes_scanned : Int32
  mut skipped_utf8_bytes : Int32
  mut ip_leaks : Int32
  mut email_leaks : Int32
  mut example_emails_observed : Int32
  mut path_leaks : Int32
  mut secret_leaks : Int32
  mut uncertain_redactions : Int32
  by_field_ip : Map[String, Int32]
  by_field_email : Map[String, Int32]
  by_field_example_email : Map[String, Int32]
  by_field_path : Map[String, Int32]
  by_field_secret : Map[String, Int32]
  skipped_fields : Map[String, Int32]
}

///|
pub(all) struct ScopedMappingStats {
  unique_scoped_ids : Int32
  scoped_id_collisions : Int32
  cross_trace_local_id_reuses : Int32
  within_trace_dup_span_ids : Int32
  dup_trace_ids : Int32
  reverse_mapping_verified : Bool
}

///|
pub(all) struct MoonTraceBatchReport {
  traces : Int32
  spans : Int32
  unique_trace_ids : Int32
  unique_local_span_ids : Int32
  false_cross_trace_dups : Int32
  scoped_mapping : ScopedMappingStats
  root_spans : Int32
  tool_spans : Int32
  generic_spans : Int32
  multi_root_spans : Int32
  running_spans : Int32
  skipped_spans : Int32
  missing_end_spans : Int32
  incomplete_spans : Int32
  unknown_extension_fields : Int32
  delta_0ms : Int32
  delta_1ms : Int32
  delta_other : Int32
  dup_span_keys : Int32
  structure_verdict : String // "GO" | "HOLD"
  privacy_verdict : String // "GO" | "HOLD"
  overall_verdict : String // "GO" | "HOLD"
  action : String // "read_only_audit"
  publishable : Bool
  answer_provenance_status : String // "unavailable"
  answer_provenance_not_applicable : Bool
  privacy : MoonTracePrivacyStats
  findings : Array[MoonTraceFinding]
}

///|
pub(all) struct PairedAuditReport {
  verdict : String // "GO" | "HOLD"
  publishable : Bool
  source_structure_verdict : String // "GO" | "HOLD"
  source_privacy_verdict : String // "GO" | "HOLD"
  source_publishable : Bool
  sidecar_structure_verdict : String // "GO" | "HOLD"
  sidecar_privacy_verdict : String // "GO" | "HOLD"
  sidecar_publishable : Bool
  pairing_verdict : String // "GO" | "HOLD"
  content_verified : Bool
  verified_citations : Int32
  failed_citations : Int32
  unverifiable_citations : Int32
  total_citations : Int32
  bound_trace_idx : Int32
  findings : Array[MoonTraceFinding]
}

///|
fn strip_bom_local(s : String) -> String {
  if s.length() > 0 && s.code_unit_at(0).to_int() == 0xFEFF {
    s.clamped_view(start=1).to_owned()
  } else {
    s
  }
}

///|
fn is_allowed_sidecar_root_key(k : String) -> Bool {
  k == "trace_id" || k == "turns" || k == "span_bindings"
}

///|
fn is_allowed_sidecar_turn_key(k : String) -> Bool {
  k == "role" ||
  k == "turn_index" ||
  k == "timestamp" ||
  k == "citations" ||
  k == "content"
}

///|
fn is_allowed_sidecar_cit_key(k : String) -> Bool {
  k == "claim_id" || k == "span_ids" || k == "role"
}

///|
/// Raw lexical check verifying every `"turn_index"` JSON number token in sidecar
/// is a mathematically exact positive Int32 (`1..2147483647`) BEFORE float parsing.
/// Rejects `1.00000000000000001`, `1.25`, `0`, `-1`, strings, objects, etc. (zero echo).
fn check_sidecar_raw_turn_index_tokens(raw : String) -> Result[Unit, String] {
  let n = raw.length()
  let mut i = 0
  while i < n {
    let c = raw.code_unit_at(i).to_int()
    if c == 34 {
      let mut p = i + 1
      let mut has_esc = false
      while p < n {
        let ch = raw.code_unit_at(p).to_int()
        if ch == 92 {
          has_esc = true
          p = p + 2
        } else if ch == 34 {
          break
        } else {
          p = p + 1
        }
      }
      if p >= n {
        return Err("structural_error: unterminated string in sidecar")
      }
      let key_raw = raw.clamped_view(start=i + 1, end=p).to_owned()
      let is_turn_idx = key_raw == "turn_index" ||
        (
          has_esc &&
          (@json.parse(raw.clamped_view(start=i, end=p + 1).to_owned()) catch {
            _ => Json::null()
          }) ==
          Json::string("turn_index")
        )
      let mut j = p + 1
      while j < n {
        let ws = raw.code_unit_at(j).to_int()
        if ws == 32 || ws == 9 || ws == 10 || ws == 13 {
          j = j + 1
        } else {
          break
        }
      }
      if is_turn_idx && j < n && raw.code_unit_at(j).to_int() == 58 {
        let mut vs = j + 1
        while vs < n {
          let ws = raw.code_unit_at(vs).to_int()
          if ws == 32 || ws == 9 || ws == 10 || ws == 13 {
            vs = vs + 1
          } else {
            break
          }
        }
        let mut ve = vs
        while ve < n {
          let d = raw.code_unit_at(ve).to_int()
          if d == 32 ||
            d == 9 ||
            d == 10 ||
            d == 13 ||
            d == 44 ||
            d == 125 ||
            d == 93 {
            break
          }
          ve = ve + 1
        }
        if !is_exact_pos_int32_token(raw, vs, ve) {
          return Err(
            "structural_error: invalid exact positive integer in sidecar turn_index",
          )
        }
        i = ve
        continue
      }
      i = p + 1
      continue
    }
    i = i + 1
  }
  Ok(())
}

///|
fn is_exact_pos_int32_token(s : String, start : Int32, end_pos : Int32) -> Bool {
  if start >= end_pos {
    return false
  }
  let mut p = start
  if s.code_unit_at(p).to_int() == 45 {
    return false
  }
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
  if first_nz < 0 {
    return false // turn_index must be >= 1
  }
  let trailing_zeros = total_digits - 1 - last_nz
  let net_exp = exp_val - frac_len.to_int64() + trailing_zeros.to_int64()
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
  val >= 1L && val <= 2147483647L
}

///|
fn is_allowed_sidecar_binding_key(k : String) -> Bool {
  k == "span_id" ||
  k == "expected_tool_name" ||
  k == "expected_end_time_ms" ||
  k == "delivered_at" ||
  k == "allow_empty_output" ||
  k == "expected_output_fingerprint"
}

///|
fn new_empty_privacy_stats() -> MoonTracePrivacyStats {
  {
    strings_scanned: 0,
    utf8_bytes_scanned: 0,
    skipped_utf8_bytes: 0,
    ip_leaks: 0,
    email_leaks: 0,
    example_emails_observed: 0,
    path_leaks: 0,
    secret_leaks: 0,
    uncertain_redactions: 0,
    by_field_ip: Map([]),
    by_field_email: Map([]),
    by_field_example_email: Map([]),
    by_field_path: Map([]),
    by_field_secret: Map([]),
    skipped_fields: Map([]),
  }
}

///|
priv struct SpanBindingRecord {
  expected_tool_name : String?
  expected_end_time_ms : Int64?
  delivered_at_ms : @tl.AuditInstant?
  allow_empty_output : Bool
  expected_output_fingerprint : String?
  invalid : Bool
}

///|
fn inc_map(m : Map[String, Int32], k : String) -> Unit {
  let cur = match m.get(k) {
    Some(v) => v
    None => 0
  }
  m.set(k, cur + 1)
}

///|
fn json_escape(s : String) -> String {
  let buf = StringBuilder()
  let chars = s.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if c == '"' {
      buf.write_string("\\\"")
    } else if c == '\\' {
      buf.write_string("\\\\")
    } else if c == '\n' {
      buf.write_string("\\n")
    } else if c == '\r' {
      buf.write_string("\\r")
    } else if c == '\t' {
      buf.write_string("\\t")
    } else if c.to_int() < 0x20 {
      buf.write_char(' ')
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
/// Serialize a Json value deterministically into valid RFC 8259 JSON text
/// so core `scan_secrets_unified` preserves exact key-value context.
fn json_to_rfc8259(val : Json) -> String {
  match val {
    Null => "null"
    True => "true"
    False => "false"
    Number(n, ..) => n.to_string()
    String(s) => "\"" + json_escape(s) + "\""
    Array(arr) => {
      let b = StringBuilder()
      b.write_char('[')
      for i = 0; i < arr.length(); i = i + 1 {
        if i > 0 {
          b.write_char(',')
        }
        b.write_string(json_to_rfc8259(arr[i]))
      }
      b.write_char(']')
      b.to_string()
    }
    Object(obj) => {
      let b = StringBuilder()
      b.write_char('{')
      let mut first = true
      for k, v in obj {
        if !first {
          b.write_char(',')
        }
        first = false
        b.write_string("\"" + json_escape(k) + "\":" + json_to_rfc8259(v))
      }
      b.write_char('}')
      b.to_string()
    }
  }
}

///|
fn is_all_digits(s : String) -> Bool {
  let chars = s.to_array()
  if chars.length() == 0 {
    return false
  }
  for i = 0; i < chars.length(); i = i + 1 {
    if chars[i] < '0' || chars[i] > '9' {
      return false
    }
  }
  true
}

///|
fn parse_uint64_decimal(s : String) -> Int64? {
  if !is_all_digits(s) {
    return None
  }
  let chars = s.to_array()
  let mut acc : Int64 = 0L
  let limit : Int64 = 9007199254740991L // JS MAX_SAFE_INTEGER
  for i = 0; i < chars.length(); i = i + 1 {
    let d = (chars[i].to_int() - '0'.to_int()).to_int64()
    if acc > (limit - d) / 10L {
      return None
    }
    acc = acc * 10L + d
  }
  Some(acc)
}

///|
/// Parse a non-negative finite millisecond timestamp from JSON number or digit-only string.
/// Returns `(value_opt, is_invalid_type_or_range)`. NEVER substitutes current wall-clock time.
fn parse_ms_field(obj : Map[String, Json], key : String) -> (Int64?, Bool) {
  match obj.get(key) {
    None => (None, false)
    Some(Null) => (None, false)
    Some(Number(n, ..)) =>
      if n < 0.0 || n != n || n > 9007199254740991.0 {
        (None, true)
      } else {
        let trunc = n.to_int64()
        if trunc.to_double() != n {
          (None, true)
        } else {
          (Some(trunc), false)
        }
      }
    Some(String(s)) =>
      match parse_uint64_decimal(s.trim().to_owned()) {
        Some(v) => (Some(v), false)
        None => (None, true)
      }
    Some(_) => (None, true)
  }
}

///|
fn is_valid_trace_key(k : String) -> Bool {
  k == "id" ||
  k == "root_span_id" ||
  k == "start_time_ms" ||
  k == "end_time_ms" ||
  k == "spans"
}

///|
fn is_valid_span_key(k : String) -> Bool {
  k == "id" ||
  k == "parent_id" ||
  k == "trace_id" ||
  k == "name" ||
  k == "start_time_ms" ||
  k == "end_time_ms" ||
  k == "duration_ms" ||
  k == "input" ||
  k == "output" ||
  k == "status" ||
  k == "error_message" ||
  k == "metadata" ||
  k == "events"
}

///|
fn is_valid_span_status(s : String) -> Bool {
  s == "Ok" || s == "Error" || s == "Running" || s == "Skipped"
}

///|
/// Scan raw JSON text of a trace line to detect duplicate keys inside the top-level `"spans"` object
/// before Map deduplication hides them.
fn count_duplicate_span_keys(raw : String) -> Int32 {
  let chars = raw.to_array()
  let n = chars.length()
  let mut i = 0
  let mut depth = 0
  let mut in_spans_obj = false
  let mut spans_depth = -1
  let seen : Map[String, Bool] = Map([])
  let mut dups = 0

  fn read_json_str(chars : Array[Char], start : Int32) -> (String, Int32) {
    let buf = StringBuilder()
    let mut p = start + 1
    while p < chars.length() {
      let c = chars[p]
      if c == '\\' && p + 1 < chars.length() {
        buf.write_char(c)
        buf.write_char(chars[p + 1])
        p = p + 2
      } else if c == '"' {
        return (buf.to_string(), p + 1)
      } else {
        buf.write_char(c)
        p = p + 1
      }
    }
    (buf.to_string(), p)
  }

  while i < n {
    let c = chars[i]
    if c == '"' {
      let (s, next_i) = read_json_str(chars, i)
      let mut j = next_i
      while j < n &&
            (
              chars[j] == ' ' ||
              chars[j] == '\t' ||
              chars[j] == '\r' ||
              chars[j] == '\n'
            ) {
        j = j + 1
      }
      let is_key = j < n && chars[j] == ':'
      if !in_spans_obj && depth == 1 && is_key && s == "spans" {
        j = j + 1
        while j < n &&
              (
                chars[j] == ' ' ||
                chars[j] == '\t' ||
                chars[j] == '\r' ||
                chars[j] == '\n'
              ) {
          j = j + 1
        }
        if j < n && chars[j] == '{' {
          in_spans_obj = true
          depth = depth + 1
          spans_depth = depth
          i = j + 1
          continue
        }
      } else if in_spans_obj && depth == spans_depth && is_key {
        if seen.contains(s) {
          dups = dups + 1
        } else {
          seen.set(s, true)
        }
      }
      i = next_i
      continue
    }
    if c == '{' || c == '[' {
      depth = depth + 1
    } else if c == '}' || c == ']' {
      if in_spans_obj && depth == spans_depth && c == '}' {
        in_spans_obj = false
        spans_depth = -1
      }
      depth = depth - 1
    }
    i = i + 1
  }
  dups
}

///|
/// Classify span conservatively; never coerce unknown spans to tool calls.
fn classify_span_kind(
  span_id : String,
  root_span_id : String,
  name : String,
) -> String {
  if span_id == root_span_id {
    "root"
  } else if name.has_prefix("tool.") ||
    name.has_prefix("tool_") ||
    name == "tool" {
    "tool"
  } else {
    "generic"
  }
}

///|
fn scan_string_for_privacy(
  stats : MoonTracePrivacyStats,
  findings : Array[MoonTraceFinding],
  trace_idx : Int32,
  loc : String,
  field_kind : String,
  text : String,
) -> Unit {
  if text == "" {
    return
  }
  stats.strings_scanned = stats.strings_scanned + 1
  stats.utf8_bytes_scanned = stats.utf8_bytes_scanned + @tl.utf8_byte_len(text)

  let ips = @tl.find_ipv4_leaks(text)
  if ips.length() > 0 {
    stats.ip_leaks = stats.ip_leaks + ips.length()
    for _i = 0; _i < ips.length(); _i = _i + 1 {
      inc_map(stats.by_field_ip, field_kind)
    }
    findings.push({
      rule_id: "R06-PII-IP",
      severity: "P0",
      trace_idx,
      location: loc,
      message: "Unredacted IPv4 address detected in Moon Trace field",
    })
  }

  // Strict default email scan (flags real org domains like ietf.org / w3.org; exempts only RFC 2606 example domains)
  let strict_emails = @tl.find_email_leaks(text)
  if strict_emails.length() > 0 {
    stats.email_leaks = stats.email_leaks + strict_emails.length()
    for _i = 0; _i < strict_emails.length(); _i = _i + 1 {
      inc_map(stats.by_field_email, field_kind)
    }
    findings.push({
      rule_id: "R06-PII-EMAIL",
      severity: "P0",
      trace_idx,
      location: loc,
      message: "Non-example email address detected in Moon Trace field",
    })
  }

  // Separately count RFC 2606 example emails observed for transparent reporting
  let all_emails = @tl.find_email_leaks(text, allowed_domains=[])
  let example_count = all_emails.length() - strict_emails.length()
  if example_count > 0 {
    stats.example_emails_observed = stats.example_emails_observed +
      example_count
    for _i = 0; _i < example_count; _i = _i + 1 {
      inc_map(stats.by_field_example_email, field_kind)
    }
  }

  let paths = @tl.find_local_path_leaks(text)
  if paths.length() > 0 {
    stats.path_leaks = stats.path_leaks + paths.length()
    for _i = 0; _i < paths.length(); _i = _i + 1 {
      inc_map(stats.by_field_path, field_kind)
    }
    findings.push({
      rule_id: "R06-PII-PATH",
      severity: "P0",
      trace_idx,
      location: loc,
      message: "Local filesystem path detected in Moon Trace field",
    })
  }

  let secrets = @tl.find_secret_leaks(text)
  if secrets.length() > 0 {
    stats.secret_leaks = stats.secret_leaks + secrets.length()
    for _i = 0; _i < secrets.length(); _i = _i + 1 {
      inc_map(stats.by_field_secret, field_kind)
    }
    findings.push({
      rule_id: "R06-SECRET",
      severity: "P0",
      trace_idx,
      location: loc,
      message: "Credential or secret token detected in Moon Trace field",
    })
  }

  if @tl.has_uncertain_redaction(text) {
    stats.uncertain_redactions = stats.uncertain_redactions + 1
    findings.push({
      rule_id: "R06-UNCERTAIN-BOUNDARY",
      severity: "P0",
      trace_idx,
      location: loc,
      message: "Uncertain secret boundary detected; refusing publishable output",
    })
  }
}

///|
/// Scan a single key-value entry preserving RFC 8259 JSON context (`{"<key>": <val>}`)
/// so core `scan_secrets_unified` detects sensitive keys (e.g. `metadata.api_key`) accurately
/// without bare concatenation ambiguity, while also recursively scanning keys and string values.
fn scan_json_kv_for_privacy(
  stats : MoonTracePrivacyStats,
  findings : Array[MoonTraceFinding],
  trace_idx : Int32,
  loc : String,
  field_kind : String,
  key : String,
  val : Json,
) -> Unit {
  // 1. Key-value secret context check via valid RFC 8259 JSON object encoding
  let kv_json = "{\"" + json_escape(key) + "\":" + json_to_rfc8259(val) + "}"
  let kv_secrets = @tl.find_secret_leaks(kv_json)
  let kv_uncertain = @tl.has_uncertain_redaction(kv_json)
  if kv_secrets.length() > 0 {
    stats.secret_leaks = stats.secret_leaks + kv_secrets.length()
    for _i = 0; _i < kv_secrets.length(); _i = _i + 1 {
      inc_map(stats.by_field_secret, field_kind)
    }
    findings.push({
      rule_id: "R06-SECRET",
      severity: "P0",
      trace_idx,
      location: loc,
      message: "Sensitive key-value credential detected in Moon Trace object field",
    })
  }
  if kv_uncertain {
    stats.uncertain_redactions = stats.uncertain_redactions + 1
    findings.push({
      rule_id: "R06-UNCERTAIN-BOUNDARY",
      severity: "P0",
      trace_idx,
      location: loc,
      message: "Uncertain secret boundary in structured Moon Trace object field",
    })
  }
  // 2. Scan key string itself for IP/email/path (avoid double counting key-value secret if already flagged)
  scan_string_for_privacy(
    stats,
    findings,
    trace_idx,
    loc + ".key",
    field_kind + "_key",
    key,
  )
  // 3. Recursively scan value for IP/email/path/secrets inside nested strings/objects/arrays
  scan_json_value_for_privacy(
    stats,
    findings,
    trace_idx,
    loc + ".value",
    field_kind,
    val,
    kv_secrets.length() > 0,
  )
}

///|
fn scan_json_value_for_privacy(
  stats : MoonTracePrivacyStats,
  findings : Array[MoonTraceFinding],
  trace_idx : Int32,
  loc : String,
  field_kind : String,
  val : Json,
  skip_direct_secret_if_kv_caught : Bool,
) -> Unit {
  match val {
    Null | Number(_, ..) | True | False => ()
    String(s) =>
      if skip_direct_secret_if_kv_caught {
        if s == "" {
          return
        }
        stats.strings_scanned = stats.strings_scanned + 1
        stats.utf8_bytes_scanned = stats.utf8_bytes_scanned +
          @tl.utf8_byte_len(s)
        let ips = @tl.find_ipv4_leaks(s)
        if ips.length() > 0 {
          stats.ip_leaks = stats.ip_leaks + ips.length()
          for _i = 0; _i < ips.length(); _i = _i + 1 {
            inc_map(stats.by_field_ip, field_kind)
          }
          findings.push({
            rule_id: "R06-PII-IP",
            severity: "P0",
            trace_idx,
            location: loc,
            message: "Unredacted IPv4 address detected in Moon Trace field",
          })
        }
        let strict_emails = @tl.find_email_leaks(s)
        if strict_emails.length() > 0 {
          stats.email_leaks = stats.email_leaks + strict_emails.length()
          for _i = 0; _i < strict_emails.length(); _i = _i + 1 {
            inc_map(stats.by_field_email, field_kind)
          }
          findings.push({
            rule_id: "R06-PII-EMAIL",
            severity: "P0",
            trace_idx,
            location: loc,
            message: "Non-example email address detected in Moon Trace field",
          })
        }
        let all_emails = @tl.find_email_leaks(s, allowed_domains=[])
        let ex = all_emails.length() - strict_emails.length()
        if ex > 0 {
          stats.example_emails_observed = stats.example_emails_observed + ex
          for _i = 0; _i < ex; _i = _i + 1 {
            inc_map(stats.by_field_example_email, field_kind)
          }
        }
        let paths = @tl.find_local_path_leaks(s)
        if paths.length() > 0 {
          stats.path_leaks = stats.path_leaks + paths.length()
          for _i = 0; _i < paths.length(); _i = _i + 1 {
            inc_map(stats.by_field_path, field_kind)
          }
          findings.push({
            rule_id: "R06-PII-PATH",
            severity: "P0",
            trace_idx,
            location: loc,
            message: "Local filesystem path detected in Moon Trace field",
          })
        }
      } else {
        scan_string_for_privacy(stats, findings, trace_idx, loc, field_kind, s)
      }
    Array(arr) =>
      for i = 0; i < arr.length(); i = i + 1 {
        scan_json_value_for_privacy(
          stats,
          findings,
          trace_idx,
          loc + "[" + (i + 1).to_string() + "]",
          field_kind,
          arr[i],
          false,
        )
      }
    Object(obj) => {
      let mut idx = 0
      for k, v in obj {
        idx = idx + 1
        scan_json_kv_for_privacy(
          stats,
          findings,
          trace_idx,
          loc + ".entry[" + idx.to_string() + "]",
          field_kind,
          k,
          v,
        )
      }
    }
  }
}

///|
pub fn parse_moon_trace_line(
  line : String,
  trace_idx : Int32,
) -> Result[MoonTraceRecord, String] {
  let clean = strip_bom_local(line)
  let dup_keys = count_duplicate_span_keys(clean)
  if dup_keys == 0 {
    match @tl.check_no_duplicate_json_keys(clean) {
      Ok(_) => ()
      Err(_) =>
        return Err("structural_error: duplicate or invalid JSON key in trace")
    }
  }
  let root_json = @json.parse(clean) catch {
    _ => return Err("structural_error: invalid JSON in trace")
  }
  let obj = match root_json {
    Object(m) => m
    _ => return Err("trace line must be a JSON object")
  }
  let trace_id = match obj.get("id") {
    Some(String(s)) => s
    _ => return Err("missing or non-string trace.id")
  }
  let root_span_id = match obj.get("root_span_id") {
    Some(String(s)) => s
    _ => return Err("missing or non-string trace.root_span_id")
  }
  let (t_start, t_start_bad) = parse_ms_field(obj, "start_time_ms")
  let (t_end, t_end_bad) = parse_ms_field(obj, "end_time_ms")
  if t_start_bad || t_end_bad {
    return Err("invalid trace timestamp field")
  }
  let trace_ext : Array[(String, Json)] = []
  for tk, tv in obj {
    if !is_valid_trace_key(tk) {
      trace_ext.push((tk, tv))
    }
  }
  let spans_obj = match obj.get("spans") {
    Some(Object(m)) => m
    _ => return Err("missing or non-object trace.spans")
  }
  let spans : Array[MoonTraceSpan] = []
  let mut seq = 0
  for map_key, span_json in spans_obj {
    seq = seq + 1
    let so = match span_json {
      Object(m) => m
      _ => return Err("span entry must be a JSON object")
    }
    let sid = match so.get("id") {
      Some(String(s)) => s
      _ => return Err("missing or non-string span.id")
    }
    let stid = match so.get("trace_id") {
      Some(String(s)) => s
      _ => return Err("missing or non-string span.trace_id")
    }
    let parent_id = match so.get("parent_id") {
      Some(String(s)) => s
      Some(Null) => ""
      None => ""
      _ => return Err("invalid span.parent_id type")
    }
    let sname = match so.get("name") {
      Some(String(s)) => s
      _ => ""
    }
    let (s_start, s_start_bad) = parse_ms_field(so, "start_time_ms")
    let (s_end, s_end_bad) = parse_ms_field(so, "end_time_ms")
    let (s_dur, _) = parse_ms_field(so, "duration_ms")
    if s_start_bad || s_end_bad {
      return Err("invalid span timestamp field")
    }
    let status = match so.get("status") {
      Some(String(s)) => s
      Some(Null) => ""
      None => ""
      Some(_) => "__INVALID_TYPE__"
    }
    let error_message_malformed = match so.get("error_message") {
      None | Some(Null) | Some(String(_)) => false
      Some(_) => true
    }
    let events_raw : Array[Json] = []
    let mut events_malformed = false
    match so.get("events") {
      None | Some(Null) => ()
      Some(Array(ea)) =>
        for ei = 0; ei < ea.length(); ei = ei + 1 {
          events_raw.push(ea[ei])
          match ea[ei] {
            Object(_) => ()
            _ => events_malformed = true
          }
        }
      Some(other) => {
        events_malformed = true
        events_raw.push(other)
      }
    }
    let ext : Array[(String, Json)] = []
    for sk, sv in so {
      if !is_valid_span_key(sk) {
        ext.push((sk, sv))
      }
    }
    spans.push({
      map_key,
      id: sid,
      scoped_id: "t" + trace_idx.to_string() + "_s" + seq.to_string(),
      trace_id: stid,
      parent_id,
      name: sname,
      kind: classify_span_kind(sid, root_span_id, sname),
      start_time_ms: s_start,
      end_time_ms: s_end,
      duration_ms: s_dur,
      status,
      input_json: so.get("input"),
      output_json: so.get("output"),
      error_message_json: so.get("error_message"),
      metadata_json: so.get("metadata"),
      events_raw,
      events_malformed,
      error_message_malformed,
      extension_fields: ext,
    })
  }
  Ok({
    trace_idx,
    id: trace_id,
    root_span_id,
    start_time_ms: t_start,
    end_time_ms: t_end,
    spans,
    dup_span_keys: dup_keys,
    extension_fields: trace_ext,
  })
}

///|
pub fn audit_moon_trace_jsonl(
  jsonl : String,
) -> Result[MoonTraceBatchReport, String] {
  let lines = jsonl.split("\n").collect()
  let unique_trace_ids : Map[String, Bool] = Map([])
  let unique_local_span_ids : Map[String, Bool] = Map([])
  let local_id_traces : Map[String, Map[String, Bool]] = Map([])
  let scoped_to_origin : Map[String, (Int32, String, String)] = Map([])
  let origin_to_scoped : Map[String, String] = Map([])
  let findings : Array[MoonTraceFinding] = []
  let privacy : MoonTracePrivacyStats = {
    strings_scanned: 0,
    utf8_bytes_scanned: 0,
    skipped_utf8_bytes: 0,
    ip_leaks: 0,
    email_leaks: 0,
    example_emails_observed: 0,
    path_leaks: 0,
    secret_leaks: 0,
    uncertain_redactions: 0,
    by_field_ip: Map([]),
    by_field_email: Map([]),
    by_field_example_email: Map([]),
    by_field_path: Map([]),
    by_field_secret: Map([]),
    skipped_fields: Map([]),
  }

  let mut trace_count = 0
  let mut span_count = 0
  let mut root_spans = 0
  let mut tool_spans = 0
  let mut generic_spans = 0
  let mut multi_root_spans = 0
  let mut running_spans = 0
  let mut skipped_spans = 0
  let mut missing_end_spans = 0
  let mut incomplete_spans = 0
  let mut unknown_extension_fields = 0
  let mut delta_0ms = 0
  let mut delta_1ms = 0
  let mut delta_other = 0
  let mut dup_span_keys = 0
  let mut dup_trace_ids = 0
  let mut within_trace_dup_span_ids = 0
  let mut scoped_id_collisions = 0
  let mut has_struct_p0 = false
  let mut has_privacy_p0 = false
  let mut has_policy_block = false

  for li = 0; li < lines.length(); li = li + 1 {
    let raw_line = lines[li].to_owned().trim().to_owned()
    if raw_line == "" {
      continue
    }
    trace_count = trace_count + 1
    let rec = match parse_moon_trace_line(raw_line, trace_count) {
      Ok(r) => r
      Err(e) => return Err("line " + (li + 1).to_string() + ": " + e)
    }

    // Duplicate trace_id detection across lines
    if unique_trace_ids.contains(rec.id) {
      dup_trace_ids = dup_trace_ids + 1
      has_struct_p0 = true
      findings.push({
        rule_id: "MT-DUP-TRACE-ID",
        severity: "P0",
        trace_idx: rec.trace_idx,
        location: "trace[" + rec.trace_idx.to_string() + "].id",
        message: "Duplicate trace.id detected across input lines",
      })
    } else {
      unique_trace_ids.set(rec.id, true)
    }

    dup_span_keys = dup_span_keys + rec.dup_span_keys
    if rec.dup_span_keys > 0 {
      has_struct_p0 = true
      findings.push({
        rule_id: "MT-DUP-SPAN-KEY",
        severity: "P0",
        trace_idx: rec.trace_idx,
        location: "trace[" + rec.trace_idx.to_string() + "].spans",
        message: "Duplicate raw span key detected inside trace.spans JSON object",
      })
    }

    // Unknown extension fields on Trace
    for ei = 0; ei < rec.extension_fields.length(); ei = ei + 1 {
      let (ek, ev) = rec.extension_fields[ei]
      unknown_extension_fields = unknown_extension_fields + 1
      has_struct_p0 = true
      let eloc = "trace[" +
        rec.trace_idx.to_string() +
        "].extension[" +
        (ei + 1).to_string() +
        "]"
      findings.push({
        rule_id: "MT-UNKNOWN-EXTENSION-FIELD",
        severity: "P0",
        trace_idx: rec.trace_idx,
        location: eloc,
        message: "Unknown extension field present on trace; scanned recursively and held from publishing",
      })
      scan_json_kv_for_privacy(
        privacy,
        findings,
        rec.trace_idx,
        eloc,
        "extension",
        ek,
        ev,
      )
    }

    // Scan trace.id for privacy
    scan_string_for_privacy(
      privacy,
      findings,
      rec.trace_idx,
      "trace[" + rec.trace_idx.to_string() + "].id",
      "trace_id",
      rec.id,
    )

    // Trace-level start/end timestamp validation
    if rec.start_time_ms is None {
      has_struct_p0 = true
      findings.push({
        rule_id: "MT-MISSING-START",
        severity: "P0",
        trace_idx: rec.trace_idx,
        location: "trace[" + rec.trace_idx.to_string() + "].start_time_ms",
        message: "Trace is missing start_time_ms",
      })
    }
    match (rec.start_time_ms, rec.end_time_ms) {
      (Some(ts), Some(te)) =>
        if te < ts {
          has_struct_p0 = true
          findings.push({
            rule_id: "MT-CLOCK-SKEW",
            severity: "P0",
            trace_idx: rec.trace_idx,
            location: "trace[" + rec.trace_idx.to_string() + "].end_time_ms",
            message: "Trace end_time_ms is earlier than start_time_ms",
          })
        }
      (_, None) => {
        has_policy_block = true
        findings.push({
          rule_id: "MT-MISSING-END",
          severity: "P1",
          trace_idx: rec.trace_idx,
          location: "trace[" + rec.trace_idx.to_string() + "].end_time_ms",
          message: "Trace is missing end_time_ms",
        })
      }
      _ => ()
    }

    // Per-trace span index (scoped to this trace only!)
    let span_by_id : Map[String, MoonTraceSpan] = Map([])
    let seen_local_dup : Map[String, Bool] = Map([])
    for si = 0; si < rec.spans.length(); si = si + 1 {
      let sp = rec.spans[si]
      span_count = span_count + 1
      unique_local_span_ids.set(sp.id, true)

      // Track cross-trace local span_id reuse accurately
      match local_id_traces.get(sp.id) {
        Some(tmap) => tmap.set(rec.trace_idx.to_string() + ":" + rec.id, true)
        None => {
          let tmap : Map[String, Bool] = Map([])
          tmap.set(rec.trace_idx.to_string() + ":" + rec.id, true)
          local_id_traces.set(sp.id, tmap)
        }
      }

      // Real bijective scoped-ID registration
      let origin_key = rec.trace_idx.to_string() +
        "\u{0000}" +
        rec.id +
        "\u{0000}" +
        sp.id
      if scoped_to_origin.contains(sp.scoped_id) ||
        origin_to_scoped.contains(origin_key) {
        scoped_id_collisions = scoped_id_collisions + 1
      } else {
        scoped_to_origin.set(sp.scoped_id, (rec.trace_idx, rec.id, sp.id))
        origin_to_scoped.set(origin_key, sp.scoped_id)
      }

      if span_by_id.contains(sp.id) {
        within_trace_dup_span_ids = within_trace_dup_span_ids + 1
        if !seen_local_dup.contains(sp.id) {
          seen_local_dup.set(sp.id, true)
          has_struct_p0 = true
          findings.push({
            rule_id: "MT-DUP-SPAN-ID",
            severity: "P0",
            trace_idx: rec.trace_idx,
            location: "trace[" +
            rec.trace_idx.to_string() +
            "].span[" +
            (si + 1).to_string() +
            "]",
            message: "Duplicate span.id within the same trace",
          })
        }
      } else {
        span_by_id.set(sp.id, sp)
      }

      if sp.kind == "root" {
        root_spans = root_spans + 1
      } else if sp.kind == "tool" {
        tool_spans = tool_spans + 1
      } else {
        generic_spans = generic_spans + 1
      }

      let sloc = "trace[" +
        rec.trace_idx.to_string() +
        "].span[" +
        (si + 1).to_string() +
        "]"

      if sp.map_key != sp.id {
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-SPAN-KEY-MISMATCH",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: sloc + ".id",
          message: "Span map key does not match span.id",
        })
      }

      if sp.trace_id != rec.id {
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-TRACE-ID-MISMATCH",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: sloc + ".trace_id",
          message: "Span trace_id does not match parent trace id",
        })
      }

      // Multi-root check
      if sp.parent_id == "" && sp.id != rec.root_span_id {
        multi_root_spans = multi_root_spans + 1
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-MULTIPLE-ROOTS",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: sloc + ".parent_id",
          message: "Multiple root spans detected (null/empty parent_id on non-root span)",
        })
      }

      // Strict status validation
      if !is_valid_span_status(sp.status) {
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-INVALID-STATUS",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: sloc + ".status",
          message: "Missing or invalid span status (expected Ok, Error, Running, or Skipped)",
        })
      } else if sp.status == "Running" {
        running_spans = running_spans + 1
        incomplete_spans = incomplete_spans + 1
        has_policy_block = true
        findings.push({
          rule_id: "MT-SPAN-RUNNING",
          severity: "P1",
          trace_idx: rec.trace_idx,
          location: sloc + ".status",
          message: "Span status is Running (incomplete execution; publishing blocked)",
        })
      } else if sp.status == "Skipped" {
        skipped_spans = skipped_spans + 1
        has_policy_block = true
        findings.push({
          rule_id: "MT-SPAN-SKIPPED",
          severity: "P1",
          trace_idx: rec.trace_idx,
          location: sloc + ".status",
          message: "Span status is Skipped (incomplete coverage; publishing blocked)",
        })
      }

      // Span start/end timestamp checks
      if sp.start_time_ms is None {
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-MISSING-START",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: sloc + ".start_time_ms",
          message: "Span is missing start_time_ms",
        })
      }
      match (sp.start_time_ms, sp.end_time_ms) {
        (Some(ss), Some(se)) =>
          if se < ss {
            has_struct_p0 = true
            findings.push({
              rule_id: "MT-CLOCK-SKEW",
              severity: "P0",
              trace_idx: rec.trace_idx,
              location: sloc + ".end_time_ms",
              message: "Span end_time_ms is earlier than start_time_ms",
            })
          }
        (_, None) => {
          missing_end_spans = missing_end_spans + 1
          incomplete_spans = incomplete_spans + 1
          has_policy_block = true
          findings.push({
            rule_id: "MT-MISSING-END",
            severity: "P1",
            trace_idx: rec.trace_idx,
            location: sloc + ".end_time_ms",
            message: "Span is missing end_time_ms (incomplete execution; publishing blocked)",
          })
        }
        _ => ()
      }

      // Malformed error_message & events checks
      if sp.error_message_malformed {
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-MALFORMED-ERROR-MESSAGE",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: sloc + ".error_message",
          message: "error_message must be null or string; malformed subtree scanned recursively",
        })
      }
      if sp.events_malformed {
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-MALFORMED-EVENTS",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: sloc + ".events",
          message: "events must be an array of objects; malformed subtree scanned recursively",
        })
      }

      // Read-only privacy audit across ALL span fields preserving key-value JSON context
      scan_string_for_privacy(
        privacy,
        findings,
        rec.trace_idx,
        sloc + ".id",
        "span_id",
        sp.id,
      )
      scan_string_for_privacy(
        privacy,
        findings,
        rec.trace_idx,
        sloc + ".name",
        "span_name",
        sp.name,
      )
      match sp.input_json {
        Some(v) =>
          scan_json_value_for_privacy(
            privacy,
            findings,
            rec.trace_idx,
            sloc + ".input",
            "input",
            v,
            false,
          )
        None => ()
      }
      match sp.output_json {
        Some(v) =>
          scan_json_value_for_privacy(
            privacy,
            findings,
            rec.trace_idx,
            sloc + ".output",
            "output",
            v,
            false,
          )
        None => ()
      }
      match sp.error_message_json {
        Some(v) =>
          scan_json_value_for_privacy(
            privacy,
            findings,
            rec.trace_idx,
            sloc + ".error_message",
            "error_message",
            v,
            false,
          )
        None => ()
      }
      match sp.metadata_json {
        Some(Object(mm)) => {
          let mut mi = 0
          for mk, mv in mm {
            mi = mi + 1
            scan_json_kv_for_privacy(
              privacy,
              findings,
              rec.trace_idx,
              sloc + ".metadata[" + mi.to_string() + "]",
              "metadata",
              mk,
              mv,
            )
          }
        }
        Some(other) =>
          scan_json_value_for_privacy(
            privacy,
            findings,
            rec.trace_idx,
            sloc + ".metadata",
            "metadata",
            other,
            false,
          )
        None => ()
      }
      for ei = 0; ei < sp.events_raw.length(); ei = ei + 1 {
        let ev = sp.events_raw[ei]
        let eloc = sloc + ".events[" + (ei + 1).to_string() + "]"
        match ev {
          Object(eo) => {
            match eo.get("name") {
              Some(v) =>
                scan_json_value_for_privacy(
                  privacy,
                  findings,
                  rec.trace_idx,
                  eloc + ".name",
                  "event_name",
                  v,
                  false,
                )
              None => ()
            }
            match eo.get("data") {
              Some(v) =>
                scan_json_value_for_privacy(
                  privacy,
                  findings,
                  rec.trace_idx,
                  eloc + ".data",
                  "event_data",
                  v,
                  false,
                )
              None => ()
            }
            for ek, ev_val in eo {
              if ek != "timestamp_ms" && ek != "name" && ek != "data" {
                unknown_extension_fields = unknown_extension_fields + 1
                has_struct_p0 = true
                findings.push({
                  rule_id: "MT-UNKNOWN-EXTENSION-FIELD",
                  severity: "P0",
                  trace_idx: rec.trace_idx,
                  location: eloc + ".extension",
                  message: "Unknown extension field present on span event; scanned recursively",
                })
                scan_json_kv_for_privacy(
                  privacy,
                  findings,
                  rec.trace_idx,
                  eloc + ".extension",
                  "event_extension",
                  ek,
                  ev_val,
                )
              }
            }
          }
          other =>
            scan_json_value_for_privacy(
              privacy,
              findings,
              rec.trace_idx,
              eloc,
              "event_malformed",
              other,
              false,
            )
        }
      }
      for ei = 0; ei < sp.extension_fields.length(); ei = ei + 1 {
        let (ek, ev) = sp.extension_fields[ei]
        unknown_extension_fields = unknown_extension_fields + 1
        has_struct_p0 = true
        let eloc = sloc + ".extension[" + (ei + 1).to_string() + "]"
        findings.push({
          rule_id: "MT-UNKNOWN-EXTENSION-FIELD",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: eloc,
          message: "Unknown extension field present on span; scanned recursively and held from publishing",
        })
        scan_json_kv_for_privacy(
          privacy,
          findings,
          rec.trace_idx,
          eloc,
          "extension",
          ek,
          ev,
        )
      }
    }

    // Root existence & exact root.end_time_ms - trace.end_time_ms delta
    match span_by_id.get(rec.root_span_id) {
      None => {
        has_struct_p0 = true
        findings.push({
          rule_id: "MT-MISSING-ROOT",
          severity: "P0",
          trace_idx: rec.trace_idx,
          location: "trace[" + rec.trace_idx.to_string() + "].root_span_id",
          message: "root_span_id not found in trace.spans",
        })
      }
      Some(root_sp) =>
        match (root_sp.end_time_ms, rec.end_time_ms) {
          (Some(re), Some(te)) => {
            let delta = re - te
            if delta == 0L {
              delta_0ms = delta_0ms + 1
            } else if delta == 1L {
              delta_1ms = delta_1ms + 1
            } else {
              delta_other = delta_other + 1
            }
          }
          _ => ()
        }
    }

    // Missing parent & parent cycle detection (per trace)
    for si = 0; si < rec.spans.length(); si = si + 1 {
      let sp = rec.spans[si]
      let sloc = "trace[" +
        rec.trace_idx.to_string() +
        "].span[" +
        (si + 1).to_string() +
        "]"
      if sp.parent_id != "" {
        if !span_by_id.contains(sp.parent_id) {
          has_struct_p0 = true
          findings.push({
            rule_id: "MT-MISSING-PARENT",
            severity: "P0",
            trace_idx: rec.trace_idx,
            location: sloc + ".parent_id",
            message: "Span parent_id references a non-existent span in this trace",
          })
        } else {
          let visited : Map[String, Bool] = Map([])
          let mut cur = sp.id
          let mut cycle = false
          while cur != "" {
            if visited.contains(cur) {
              cycle = true
              break
            }
            visited.set(cur, true)
            match span_by_id.get(cur) {
              Some(node) => cur = node.parent_id
              None => break
            }
          }
          if cycle {
            has_struct_p0 = true
            findings.push({
              rule_id: "MT-PARENT-CYCLE",
              severity: "P0",
              trace_idx: rec.trace_idx,
              location: sloc + ".parent_id",
              message: "Parent span reference chain contains a cycle",
            })
          }
        }
      }
    }
  }

  // Empty / whitespace-only input MUST NEVER be publishable
  if trace_count == 0 {
    has_struct_p0 = true
    findings.push({
      rule_id: "MT-EMPTY-DATASET",
      severity: "P0",
      trace_idx: 0,
      location: "dataset",
      message: "Input JSONL contains zero Moon Trace records",
    })
  }

  // Compute real cross-trace local ID reuses and verify reverse bijective mapping
  let mut cross_trace_reuses = 0
  for _lid, tmap in local_id_traces {
    if tmap.length() > 1 {
      cross_trace_reuses = cross_trace_reuses + 1
    }
  }
  let mut reverse_ok = scoped_id_collisions == 0
  for scoped_id, orig in scoped_to_origin {
    let okey = orig.0.to_string() + "\u{0000}" + orig.1 + "\u{0000}" + orig.2
    match origin_to_scoped.get(okey) {
      Some(s) => if s != scoped_id { reverse_ok = false }
      None => reverse_ok = false
    }
  }

  if privacy.ip_leaks > 0 ||
    privacy.email_leaks > 0 ||
    privacy.path_leaks > 0 ||
    privacy.secret_leaks > 0 ||
    privacy.uncertain_redactions > 0 {
    has_privacy_p0 = true
  }

  let struct_v = if has_struct_p0 { "HOLD" } else { "GO" }
  let priv_v = if has_privacy_p0 { "HOLD" } else { "GO" }
  let publishable = trace_count > 0 &&
    !has_struct_p0 &&
    !has_privacy_p0 &&
    !has_policy_block &&
    privacy.skipped_utf8_bytes == 0 &&
    reverse_ok
  let overall_v = if publishable { "GO" } else { "HOLD" }

  Ok({
    traces: trace_count,
    spans: span_count,
    unique_trace_ids: unique_trace_ids.length(),
    unique_local_span_ids: unique_local_span_ids.length(),
    false_cross_trace_dups: scoped_id_collisions,
    scoped_mapping: {
      unique_scoped_ids: scoped_to_origin.length(),
      scoped_id_collisions,
      cross_trace_local_id_reuses: cross_trace_reuses,
      within_trace_dup_span_ids,
      dup_trace_ids,
      reverse_mapping_verified: reverse_ok,
    },
    root_spans,
    tool_spans,
    generic_spans,
    multi_root_spans,
    running_spans,
    skipped_spans,
    missing_end_spans,
    incomplete_spans,
    unknown_extension_fields,
    delta_0ms,
    delta_1ms,
    delta_other,
    dup_span_keys,
    structure_verdict: struct_v,
    privacy_verdict: priv_v,
    overall_verdict: overall_v,
    action: "read_only_audit",
    publishable,
    answer_provenance_status: "unavailable",
    answer_provenance_not_applicable: true,
    privacy,
    findings,
  })
}

///|
/// Real Trace + Sidecar binding verification:
/// Requires BOTH the real Moon Trace JSONL and an explicit sidecar JSON:
/// `{ "trace_id": "...", "turns": [{ "turn_index": 2, "role": "assistant", "timestamp": "...", "citations": [{ "claim_id": "...", "span_ids": ["span_2"], "role": "supporting" }] }], "span_bindings": [{ "span_id": "span_2", "expected_tool_name": "tool.fetch", "expected_end_time_ms": 123, "delivered_at": "..." }] }`
/// Never fabricates facts and never resolves a same-named `span_id` from a different trace.
/// Strictly audits source Trace structure first, validates every turn/citation/span_id/binding,
/// rejects duplicate bindings order-independently, never masks pre-finish delivery with max(),
/// guarantees `verified + failed + unverifiable == total`, and refuses GO when verified == 0.
pub fn audit_moon_trace_with_sidecar(
  trace_jsonl : String,
  sidecar_json : String,
) -> Result[PairedAuditReport, String] {
  let clean_trace_jsonl = strip_bom_local(trace_jsonl)
  let clean_sidecar_json = strip_bom_local(sidecar_json)
  // Pre-parse raw all-key duplicate & nesting depth checks on BOTH trace lines and sidecar.
  // Guarantees ZERO fallback to Map deduplication and ZERO raw key/value echo in errors.
  let raw_lines = clean_trace_jsonl.split("\n").collect()
  for li = 0; li < raw_lines.length(); li = li + 1 {
    let raw = raw_lines[li].to_owned().trim().to_owned()
    if raw == "" {
      continue
    }
    match @tl.check_no_duplicate_json_keys(raw) {
      Ok(_) => ()
      Err(_) =>
        return Err(
          "structural_error: duplicate JSON key or depth violation in trace line " +
          (li + 1).to_string(),
        )
    }
  }
  match @tl.check_no_duplicate_json_keys(clean_sidecar_json) {
    Ok(_) => ()
    Err(_) =>
      return Err(
        "structural_error: duplicate JSON key or depth violation in sidecar",
      )
  }
  match check_sidecar_raw_turn_index_tokens(clean_sidecar_json) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }

  let src_audit = match audit_moon_trace_jsonl(clean_trace_jsonl) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  let src_struct_v = src_audit.structure_verdict
  let src_priv_v = src_audit.privacy_verdict
  let src_publishable = src_audit.publishable

  let lines = clean_trace_jsonl.split("\n").collect()
  let traces : Array[MoonTraceRecord] = []
  let trace_counts : Map[String, Int32] = Map([])
  for li = 0; li < lines.length(); li = li + 1 {
    let raw = lines[li].to_owned().trim().to_owned()
    if raw == "" {
      continue
    }
    let rec = match parse_moon_trace_line(raw, traces.length() + 1) {
      Ok(r) => r
      Err(e) => return Err("trace line " + (li + 1).to_string() + ": " + e)
    }
    inc_map(trace_counts, rec.id)
    traces.push(rec)
  }
  let sc_json = @json.parse(clean_sidecar_json) catch {
    _ => return Err("structural_error: invalid sidecar JSON")
  }
  let sc_obj = match sc_json {
    Object(m) => m
    _ => return Err("structural_error: sidecar must be a JSON object")
  }
  // Strict sidecar root allowlist (zero echo of unknown key names/values -> CLI exit 2)
  for sk, _ in sc_obj {
    if !is_allowed_sidecar_root_key(sk) {
      return Err("structural_error: unknown field in sidecar root")
    }
  }
  let want_trace_id = match sc_obj.get("trace_id") {
    Some(String(s)) =>
      if s.trim().to_owned() == "" {
        return Err("structural_error: sidecar trace_id must be non-blank")
      } else {
        s
      }
    _ => return Err("structural_error: sidecar missing string trace_id")
  }

  let findings : Array[MoonTraceFinding] = []
  let sc_priv = new_empty_privacy_stats()
  scan_string_for_privacy(
    sc_priv, findings, 0, "sidecar.trace_id", "sidecar_id", want_trace_id,
  )
  let mut verified = 0
  let mut failed = 0
  let mut unverifiable = 0
  let mut total = 0
  let mut content_verified_all = true
  let mut saw_content_fp = false

  if src_struct_v != "GO" {
    findings.push({
      rule_id: "PAIRED-SOURCE-TRACE-INVALID",
      severity: "P0",
      trace_idx: 0,
      location: "trace",
      message: "Source Moon Trace failed structural validation; pairing cannot grant GO",
    })
  }

  let match_count = match trace_counts.get(want_trace_id) {
    Some(c) => c
    None => 0
  }
  if match_count == 0 {
    findings.push({
      rule_id: "PAIRED-TRACE-MISMATCH",
      severity: "P0",
      trace_idx: 0,
      location: "sidecar.trace_id",
      message: "Sidecar trace_id does not match any trace in provided Moon Trace input",
    })
    let sc_priv_v = if sc_priv.ip_leaks > 0 ||
      sc_priv.email_leaks > 0 ||
      sc_priv.path_leaks > 0 ||
      sc_priv.secret_leaks > 0 ||
      sc_priv.uncertain_redactions > 0 {
      "HOLD"
    } else {
      "GO"
    }
    return Ok({
      verdict: "HOLD",
      publishable: false,
      source_structure_verdict: src_struct_v,
      source_privacy_verdict: src_priv_v,
      source_publishable: src_publishable,
      sidecar_structure_verdict: "GO",
      sidecar_privacy_verdict: sc_priv_v,
      sidecar_publishable: false,
      pairing_verdict: "HOLD",
      content_verified: false,
      verified_citations: 0,
      failed_citations: 0,
      unverifiable_citations: 0,
      total_citations: 0,
      bound_trace_idx: 0,
      findings,
    })
  }
  if match_count > 1 {
    findings.push({
      rule_id: "PAIRED-DUP-TRACE-ID",
      severity: "P0",
      trace_idx: 0,
      location: "sidecar.trace_id",
      message: "Duplicate trace.id in Moon Trace input makes sidecar binding ambiguous",
    })
    let sc_priv_v = if sc_priv.ip_leaks > 0 ||
      sc_priv.email_leaks > 0 ||
      sc_priv.path_leaks > 0 ||
      sc_priv.secret_leaks > 0 ||
      sc_priv.uncertain_redactions > 0 {
      "HOLD"
    } else {
      "GO"
    }
    return Ok({
      verdict: "HOLD",
      publishable: false,
      source_structure_verdict: src_struct_v,
      source_privacy_verdict: src_priv_v,
      source_publishable: src_publishable,
      sidecar_structure_verdict: "GO",
      sidecar_privacy_verdict: sc_priv_v,
      sidecar_publishable: false,
      pairing_verdict: "HOLD",
      content_verified: false,
      verified_citations: 0,
      failed_citations: 0,
      unverifiable_citations: 0,
      total_citations: 0,
      bound_trace_idx: 0,
      findings,
    })
  }

  // Locate the single bound trace
  let mut bound = traces[0]
  for ti = 0; ti < traces.length(); ti = ti + 1 {
    if traces[ti].id == want_trace_id {
      bound = traces[ti]
      break
    }
  }

  // Index spans strictly inside bound trace and track duplicate span IDs
  let span_by_id : Map[String, MoonTraceSpan] = Map([])
  let dup_span_ids : Map[String, Bool] = Map([])
  for si = 0; si < bound.spans.length(); si = si + 1 {
    let sp = bound.spans[si]
    if span_by_id.contains(sp.id) {
      dup_span_ids.set(sp.id, true)
    } else {
      span_by_id.set(sp.id, sp)
    }
  }
  if bound.dup_span_keys > 0 || dup_span_ids.length() > 0 {
    findings.push({
      rule_id: "PAIRED-DUP-SPAN-ID",
      severity: "P0",
      trace_idx: bound.trace_idx,
      location: "trace[" + bound.trace_idx.to_string() + "].spans",
      message: "Duplicate span key/id inside bound trace prevents unambiguous verification",
    })
  }

  // Strict, order-independent indexing of span_bindings
  let bindings : Map[String, SpanBindingRecord] = Map([])
  let dup_binding_ids : Map[String, Bool] = Map([])
  match sc_obj.get("span_bindings") {
    None | Some(Null) => ()
    Some(Array(arr)) =>
      for bi = 0; bi < arr.length(); bi = bi + 1 {
        let bloc = "span_bindings[" + (bi + 1).to_string() + "]"
        let bo = match arr[bi] {
          Object(m) => m
          _ => {
            findings.push({
              rule_id: "PAIRED-INVALID-BINDING",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: bloc,
              message: "span_bindings entry must be a JSON object",
            })
            continue
          }
        }
        for bk, _ in bo {
          if !is_allowed_sidecar_binding_key(bk) {
            return Err("structural_error: unknown field in sidecar " + bloc)
          }
        }
        let sid = match bo.get("span_id") {
          Some(String(s)) => s.trim().to_owned()
          _ => ""
        }
        if sid != "" {
          scan_string_for_privacy(
            sc_priv,
            findings,
            bound.trace_idx,
            "sidecar." + bloc + ".span_id",
            "sidecar_id",
            sid,
          )
        }
        if sid == "" {
          findings.push({
            rule_id: "PAIRED-INVALID-BINDING",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: bloc + ".span_id",
            message: "span_bindings entry missing non-blank string span_id",
          })
          continue
        }
        if !span_by_id.contains(sid) {
          findings.push({
            rule_id: "PAIRED-ORPHAN-BINDING",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: bloc + ".span_id",
            message: "span_bindings references a span_id that does not exist in bound trace",
          })
        }
        let mut entry_invalid = false
        let expected_tool_name : String? = match bo.get("expected_tool_name") {
          None | Some(Null) => None
          Some(String(tn)) =>
            if tn.trim().to_owned() == "" {
              entry_invalid = true
              findings.push({
                rule_id: "PAIRED-INVALID-BINDING",
                severity: "P0",
                trace_idx: bound.trace_idx,
                location: bloc + ".expected_tool_name",
                message: "expected_tool_name must be a non-blank string",
              })
              None
            } else {
              scan_string_for_privacy(
                sc_priv,
                findings,
                bound.trace_idx,
                "sidecar." + bloc + ".expected_tool_name",
                "sidecar_id",
                tn,
              )
              Some(tn)
            }
          Some(_) => {
            entry_invalid = true
            findings.push({
              rule_id: "PAIRED-INVALID-BINDING",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: bloc + ".expected_tool_name",
              message: "expected_tool_name must be a string",
            })
            None
          }
        }
        let (expected_end_time_ms, exp_end_bad) = parse_ms_field(
          bo, "expected_end_time_ms",
        )
        if exp_end_bad {
          entry_invalid = true
          findings.push({
            rule_id: "PAIRED-INVALID-EXPECTED-END",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: bloc + ".expected_end_time_ms",
            message: "Invalid expected_end_time_ms in sidecar span binding",
          })
        }
        let delivered_at_ms : @tl.AuditInstant? = match bo.get("delivered_at") {
          None | Some(Null) => None
          Some(String(ds)) =>
            match @tl.parse_audit_instant(ds) {
              Ok(ms) => Some(ms)
              Err(_) => {
                entry_invalid = true
                findings.push({
                  rule_id: "PAIRED-INVALID-DELIVERY",
                  severity: "P0",
                  trace_idx: bound.trace_idx,
                  location: bloc + ".delivered_at",
                  message: "Invalid RFC 3339 delivered_at timestamp in sidecar span binding",
                })
                None
              }
            }
          Some(_) => {
            entry_invalid = true
            findings.push({
              rule_id: "PAIRED-INVALID-DELIVERY",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: bloc + ".delivered_at",
              message: "delivered_at must be an RFC 3339 string, not a number or object",
            })
            None
          }
        }
        let allow_empty_output = match bo.get("allow_empty_output") {
          None | Some(Null) => false
          Some(True) => true
          Some(False) => false
          Some(_) => {
            entry_invalid = true
            findings.push({
              rule_id: "PAIRED-INVALID-BINDING",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: bloc + ".allow_empty_output",
              message: "allow_empty_output must be a boolean",
            })
            false
          }
        }
        let expected_output_fingerprint : String? = match
          bo.get("expected_output_fingerprint") {
          None | Some(Null) => None
          Some(String(fp)) =>
            if fp.trim().to_owned() == "" {
              entry_invalid = true
              None
            } else {
              scan_string_for_privacy(
                sc_priv,
                findings,
                bound.trace_idx,
                "sidecar." + bloc + ".expected_output_fingerprint",
                "sidecar_id",
                fp,
              )
              Some(fp)
            }
          Some(_) => {
            entry_invalid = true
            findings.push({
              rule_id: "PAIRED-INVALID-BINDING",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: bloc + ".expected_output_fingerprint",
              message: "expected_output_fingerprint must be a string",
            })
            None
          }
        }
        if bindings.contains(sid) {
          dup_binding_ids.set(sid, true)
          findings.push({
            rule_id: "PAIRED-DUP-SPAN-BINDING",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: bloc + ".span_id",
            message: "Duplicate span_bindings entry for same span_id (order-independent rejection)",
          })
        } else {
          bindings.set(sid, {
            expected_tool_name,
            expected_end_time_ms,
            delivered_at_ms,
            allow_empty_output,
            expected_output_fingerprint,
            invalid: entry_invalid,
          })
        }
      }
    Some(_) =>
      findings.push({
        rule_id: "PAIRED-INVALID-BINDING",
        severity: "P0",
        trace_idx: bound.trace_idx,
        location: "span_bindings",
        message: "span_bindings must be an array",
      })
  }

  let turns = match sc_obj.get("turns") {
    Some(Array(arr)) => arr
    _ => return Err("sidecar missing turns array")
  }
  if turns.length() == 0 {
    findings.push({
      rule_id: "R08-UNVERIFIABLE-EVIDENCE",
      severity: "P0",
      trace_idx: bound.trace_idx,
      location: "turns",
      message: "Sidecar turns array is empty",
    })
  }
  let mut assistant_turns = 0
  for ti = 0; ti < turns.length(); ti = ti + 1 {
    let tloc = "turn[" + (ti + 1).to_string() + "]"
    let to = match turns[ti] {
      Object(m) => m
      _ => {
        findings.push({
          rule_id: "PAIRED-INVALID-TURN",
          severity: "P0",
          trace_idx: bound.trace_idx,
          location: tloc,
          message: "Turn entry must be a JSON object",
        })
        continue
      }
    }
    for tk, _ in to {
      if !is_allowed_sidecar_turn_key(tk) {
        return Err("structural_error: unknown field in sidecar " + tloc)
      }
    }
    match to.get("content") {
      Some(String(tc)) =>
        scan_string_for_privacy(
          sc_priv,
          findings,
          bound.trace_idx,
          "sidecar." + tloc + ".content",
          "sidecar_content",
          tc,
        )
      Some(_) =>
        return Err(
          "structural_error: invalid content type in sidecar " +
          tloc +
          " (expected string)",
        )
      None => ()
    }
    match to.get("timestamp") {
      Some(String(ts_raw)) => {
        match @tl.parse_iso8601_ms(ts_raw) {
          Ok(_) => ()
          Err(_) =>
            return Err(
              "structural_error: invalid RFC 3339 timestamp in sidecar " + tloc,
            )
        }
        scan_string_for_privacy(
          sc_priv,
          findings,
          bound.trace_idx,
          "sidecar." + tloc + ".timestamp",
          "sidecar_id",
          ts_raw,
        )
      }
      Some(_) =>
        return Err(
          "structural_error: invalid timestamp type in sidecar " + tloc,
        )
      None => ()
    }
    match to.get("turn_index") {
      Some(Number(n, ..)) =>
        if n < 1.0 || n > 2147483647.0 || n.floor() != n {
          return Err("structural_error: invalid turn_index in sidecar " + tloc)
        }
      Some(_) =>
        return Err(
          "structural_error: invalid turn_index type in sidecar " + tloc,
        )
      None => ()
    }
    let role = match to.get("role") {
      Some(String(s)) => s
      Some(_) =>
        return Err("structural_error: invalid role type in sidecar " + tloc)
      None => ""
    }
    if role != "user" &&
      role != "assistant" &&
      role != "system" &&
      role != "tool" {
      findings.push({
        rule_id: "PAIRED-INVALID-TURN-ROLE",
        severity: "P0",
        trace_idx: bound.trace_idx,
        location: tloc + ".role",
        message: "Invalid or non-canonical turn role (expected lowercase user, assistant, system, or tool)",
      })
      continue
    }
    if role != "assistant" {
      match to.get("citations") {
        None => ()
        Some(Array(ca)) =>
          if ca.length() > 0 {
            return Err(
              "structural_error: non-assistant turn contains non-empty citations in sidecar " +
              tloc,
            )
          }
        Some(_) =>
          return Err(
            "structural_error: invalid citations type in sidecar " + tloc,
          )
      }
      continue
    }
    assistant_turns = assistant_turns + 1
    let ans_ms : @tl.AuditInstant? = match to.get("timestamp") {
      Some(String(ts)) =>
        match @tl.parse_audit_instant(ts) {
          Ok(ms) => Some(ms)
          Err(_) => None
        }
      _ => None
    }
    let cits = match to.get("citations") {
      Some(Array(ca)) => ca
      _ => {
        findings.push({
          rule_id: "PAIRED-EMPTY-CITATION-SPANS",
          severity: "P0",
          trace_idx: bound.trace_idx,
          location: tloc + ".citations",
          message: "Assistant turn is missing citations array",
        })
        continue
      }
    }
    if cits.length() == 0 {
      findings.push({
        rule_id: "R08-UNVERIFIABLE-EVIDENCE",
        severity: "P0",
        trace_idx: bound.trace_idx,
        location: tloc + ".citations",
        message: "Assistant turn has zero explicit sidecar citations",
      })
      continue
    }
    for ci = 0; ci < cits.length(); ci = ci + 1 {
      let cit_loc = tloc + ".citations[" + (ci + 1).to_string() + "]"
      let co = match cits[ci] {
        Object(m) => m
        _ => {
          total = total + 1
          failed = failed + 1
          findings.push({
            rule_id: "PAIRED-MALFORMED-CITATION",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: cit_loc,
            message: "Citation entry must be a non-null JSON object",
          })
          continue
        }
      }
      for ck, _ in co {
        if !is_allowed_sidecar_cit_key(ck) {
          return Err("structural_error: unknown field in sidecar " + cit_loc)
        }
      }
      match co.get("claim_id") {
        Some(String(cid_val)) =>
          scan_string_for_privacy(
            sc_priv,
            findings,
            bound.trace_idx,
            "sidecar." + cit_loc + ".claim_id",
            "sidecar_id",
            cid_val,
          )
        Some(_) =>
          return Err(
            "structural_error: invalid claim_id type in sidecar " + cit_loc,
          )
        None => ()
      }
      let mut cit_role_norm = "supporting"
      let mut cit_role_invalid = false
      match co.get("role") {
        None => ()
        Some(String(r)) => {
          let lower = to_ascii_lower_local(r)
          if lower == "supporting" || lower == "negative_evidence" {
            cit_role_norm = lower
          } else {
            cit_role_invalid = true
          }
        }
        Some(_) => cit_role_invalid = true
      }
      let span_ids = match co.get("span_ids") {
        Some(Array(sa)) => sa
        _ => {
          total = total + 1
          failed = failed + 1
          findings.push({
            rule_id: "PAIRED-EMPTY-CITATION-SPANS",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: cit_loc + ".span_ids",
            message: "Citation is missing required span_ids array",
          })
          continue
        }
      }
      if span_ids.length() == 0 {
        total = total + 1
        failed = failed + 1
        findings.push({
          rule_id: "PAIRED-EMPTY-CITATION-SPANS",
          severity: "P0",
          trace_idx: bound.trace_idx,
          location: cit_loc + ".span_ids",
          message: "Citation span_ids array must not be empty",
        })
        continue
      }
      for si = 0; si < span_ids.length(); si = si + 1 {
        total = total + 1
        let cloc = cit_loc + ".span[" + (si + 1).to_string() + "]"
        if cit_role_invalid {
          failed = failed + 1
          findings.push({
            rule_id: "PAIRED-INVALID-ROLE",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: cloc,
            message: "Unknown or invalid citation role (expected supporting or negative_evidence)",
          })
          continue
        }
        let target_sid = match span_ids[si] {
          String(s) => s.trim().to_owned()
          _ =>
            return Err(
              "structural_error: invalid span_ids element type in sidecar " +
              cit_loc,
            )
        }
        if target_sid != "" {
          scan_string_for_privacy(
            sc_priv,
            findings,
            bound.trace_idx,
            "sidecar." + cloc,
            "sidecar_id",
            target_sid,
          )
        }
        if target_sid == "" || !span_by_id.contains(target_sid) {
          failed = failed + 1
          findings.push({
            rule_id: "PAIRED-MISSING-SPAN",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: cloc,
            message: "Cited span_id is blank or does not exist inside bound trace (never falls back to other traces)",
          })
          continue
        }
        if bound.dup_span_keys > 0 || dup_span_ids.contains(target_sid) {
          unverifiable = unverifiable + 1
          findings.push({
            rule_id: "PAIRED-DUP-SPAN-ID",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: cloc,
            message: "Cited span_id is ambiguous due to duplicate span key/id in bound trace",
          })
          continue
        }
        if dup_binding_ids.contains(target_sid) {
          failed = failed + 1
          findings.push({
            rule_id: "PAIRED-DUP-SPAN-BINDING",
            severity: "P0",
            trace_idx: bound.trace_idx,
            location: cloc,
            message: "Cited span_id has duplicate span_bindings entries (ambiguous binding)",
          })
          continue
        }
        if src_struct_v != "GO" {
          failed = failed + 1
          continue
        }
        let sp = match span_by_id.get(target_sid) {
          Some(v) => v
          None => {
            failed = failed + 1
            continue
          }
        }
        let mut is_failed = false
        let mut is_unverifiable = false

        let binding_opt = bindings.get(target_sid)
        match binding_opt {
          Some(b) => {
            if b.invalid {
              is_failed = true
            }
            match b.expected_tool_name {
              Some(expected_tool) =>
                if sp.name != expected_tool {
                  is_failed = true
                  findings.push({
                    rule_id: "PAIRED-TOOL-MISMATCH",
                    severity: "P0",
                    trace_idx: bound.trace_idx,
                    location: cloc,
                    message: "Bound span name does not match expected tool name in sidecar",
                  })
                }
              None => ()
            }
            match b.expected_end_time_ms {
              Some(exp_end) =>
                match sp.end_time_ms {
                  Some(actual_end) =>
                    if actual_end != exp_end {
                      is_failed = true
                      findings.push({
                        rule_id: "PAIRED-TIME-MISMATCH",
                        severity: "P0",
                        trace_idx: bound.trace_idx,
                        location: cloc,
                        message: "Bound span end_time_ms differs from sidecar expected_end_time_ms",
                      })
                    }
                  None => {
                    is_failed = true
                    findings.push({
                      rule_id: "PAIRED-INCOMPLETE-OR-FAILED-SPAN",
                      severity: "P0",
                      trace_idx: bound.trace_idx,
                      location: cloc,
                      message: "Bound span is missing end_time_ms",
                    })
                  }
                }
              None => ()
            }
            match b.expected_output_fingerprint {
              Some(exp_fp) => {
                saw_content_fp = true
                let out_str = match sp.output_json {
                  Some(String(s)) => s
                  _ => ""
                }
                if @tl.content_fingerprint(out_str) != exp_fp {
                  is_failed = true
                  content_verified_all = false
                  findings.push({
                    rule_id: "PAIRED-CONTENT-MISMATCH",
                    severity: "P0",
                    trace_idx: bound.trace_idx,
                    location: cloc,
                    message: "Bound span output fingerprint differs from sidecar declaration",
                  })
                }
              }
              None => ()
            }
          }
          None => ()
        }

        if cit_role_norm == "supporting" {
          if sp.status != "Ok" {
            is_failed = true
            findings.push({
              rule_id: "PAIRED-INCOMPLETE-OR-FAILED-SPAN",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: cloc,
              message: "Supporting citation points to non-Ok Moon Trace span",
            })
          }
          let allow_empty = match binding_opt {
            Some(b) => b.allow_empty_output
            None => false
          }
          let output_nonempty = match sp.output_json {
            Some(String(s)) => s.trim().to_owned() != ""
            Some(Null) | None => false
            Some(_) => true
          }
          if !output_nonempty && !allow_empty {
            is_failed = true
            findings.push({
              rule_id: "PAIRED-EMPTY-OUTPUT",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: cloc,
              message: "Supporting citation span has empty output without allow_empty_output=true",
            })
          }
        }

        match (ans_ms, sp.end_time_ms) {
          (Some(a_ms), Some(e_ms)) => {
            let mut avail_ms = @tl.AuditInstant::from_millis(e_ms)
            match binding_opt {
              Some(b) =>
                match b.delivered_at_ms {
                  Some(d_ms) =>
                    if d_ms < avail_ms {
                      // NEVER mask pre-finish delivery with max(d_ms, e_ms)!
                      is_failed = true
                      findings.push({
                        rule_id: "R08-INVALID-ASYNC-LIFECYCLE",
                        severity: "P0",
                        trace_idx: bound.trace_idx,
                        location: cloc,
                        message: "Sidecar delivered_at precedes bound span end_time_ms",
                      })
                    } else {
                      avail_ms = d_ms
                    }
                  None => ()
                }
              None => ()
            }
            if avail_ms > a_ms {
              is_failed = true
              let delta = avail_ms.delay_label(a_ms)
              findings.push({
                rule_id: "R08-FUTURE-EVIDENCE",
                severity: "P0",
                trace_idx: bound.trace_idx,
                location: cloc,
                message: "Future evidence violation: bound span became available " +
                delta +
                " ms after assistant turn timestamp",
              })
            }
          }
          _ => {
            is_unverifiable = true
            findings.push({
              rule_id: "R08-UNVERIFIABLE-EVIDENCE",
              severity: "P0",
              trace_idx: bound.trace_idx,
              location: cloc,
              message: "Missing assistant or span end timestamp prevents causal verification",
            })
          }
        }

        if is_failed {
          failed = failed + 1
        } else if is_unverifiable {
          unverifiable = unverifiable + 1
        } else {
          verified = verified + 1
        }
      }
    }
  }
  if assistant_turns == 0 {
    findings.push({
      rule_id: "R08-UNVERIFIABLE-EVIDENCE",
      severity: "P0",
      trace_idx: bound.trace_idx,
      location: "turns",
      message: "Sidecar contains zero assistant turns",
    })
  }
  if verified == 0 {
    findings.push({
      rule_id: "PAIRED-NO-VERIFIED-EVIDENCE",
      severity: "P0",
      trace_idx: bound.trace_idx,
      location: "citations",
      message: "Pairing verified zero citations; GO is forbidden without verified evidence",
    })
  }

  let sc_priv_v = if sc_priv.ip_leaks > 0 ||
    sc_priv.email_leaks > 0 ||
    sc_priv.path_leaks > 0 ||
    sc_priv.secret_leaks > 0 ||
    sc_priv.uncertain_redactions > 0 {
    "HOLD"
  } else {
    "GO"
  }
  let mut has_pairing_p0 = false
  for i = 0; i < findings.length(); i = i + 1 {
    if findings[i].severity == "P0" &&
      findings[i].rule_id != "PAIRED-SOURCE-TRACE-INVALID" &&
      !findings[i].rule_id.has_prefix("R06-") {
      has_pairing_p0 = true
      break
    }
  }
  let pairing_v = if has_pairing_p0 || verified == 0 { "HOLD" } else { "GO" }
  let sc_publishable = sc_priv_v == "GO" && pairing_v == "GO"
  let overall_publishable = src_publishable && sc_publishable
  let overall_v = if overall_publishable { "GO" } else { "HOLD" }
  Ok({
    verdict: overall_v,
    publishable: overall_publishable,
    source_structure_verdict: src_struct_v,
    source_privacy_verdict: src_priv_v,
    source_publishable: src_publishable,
    sidecar_structure_verdict: "GO",
    sidecar_privacy_verdict: sc_priv_v,
    sidecar_publishable: sc_publishable,
    pairing_verdict: pairing_v,
    content_verified: saw_content_fp && content_verified_all,
    verified_citations: verified,
    failed_citations: failed,
    unverifiable_citations: unverifiable,
    total_citations: total,
    bound_trace_idx: bound.trace_idx,
    findings,
  })
}

///|
fn to_ascii_lower_local(s : String) -> String {
  let b = StringBuilder()
  let chars = s.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if c >= 'A' && c <= 'Z' {
      b.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      b.write_char(c)
    }
  }
  b.to_string()
}

///|
/// Standalone provenance audit kept for backwards compatibility on self-contained JSONL.
pub fn audit_sidecar_provenance(
  jsonl : String,
) -> Result[@tl.ProvenanceAuditReport, String] {
  @tl.audit_provenance_jsonl(jsonl, config=@tl.ProvenanceConfig::strict())
}

///|
pub fn render_sidecar_json(rep : @tl.ProvenanceAuditReport) -> String {
  @tl.render_provenance_json(rep)
}

///|
fn render_int_map(m : Map[String, Int32]) -> String {
  let b = StringBuilder()
  b.write_char('{')
  let mut first = true
  for k, v in m {
    if !first {
      b.write_char(',')
    }
    first = false
    b.write_string("\"" + json_escape(k) + "\":" + v.to_string())
  }
  b.write_char('}')
  b.to_string()
}

///|
fn render_findings_json(findings : Array[MoonTraceFinding]) -> String {
  let b = StringBuilder()
  b.write_char('[')
  for i = 0; i < findings.length(); i = i + 1 {
    if i > 0 {
      b.write_char(',')
    }
    let f = findings[i]
    b.write_string(
      "{\"rule_id\":\"" +
      json_escape(f.rule_id) +
      "\",\"severity\":\"" +
      json_escape(f.severity) +
      "\",\"trace_idx\":" +
      f.trace_idx.to_string() +
      ",\"location\":\"" +
      json_escape(f.location) +
      "\",\"message\":\"" +
      json_escape(f.message) +
      "\"}",
    )
  }
  b.write_char(']')
  b.to_string()
}

///|
pub fn render_paired_report_json(rep : PairedAuditReport) -> String {
  "{\"verdict\":\"" +
  rep.verdict +
  "\",\"publishable\":" +
  (if rep.publishable { "true" } else { "false" }) +
  ",\"source_structure_verdict\":\"" +
  rep.source_structure_verdict +
  "\",\"source_privacy_verdict\":\"" +
  rep.source_privacy_verdict +
  "\",\"source_publishable\":" +
  (if rep.source_publishable { "true" } else { "false" }) +
  ",\"sidecar_structure_verdict\":\"" +
  rep.sidecar_structure_verdict +
  "\",\"sidecar_privacy_verdict\":\"" +
  rep.sidecar_privacy_verdict +
  "\",\"sidecar_publishable\":" +
  (if rep.sidecar_publishable { "true" } else { "false" }) +
  ",\"pairing_verdict\":\"" +
  rep.pairing_verdict +
  "\",\"content_verified\":" +
  (if rep.content_verified { "true" } else { "false" }) +
  ",\"bound_trace_idx\":" +
  rep.bound_trace_idx.to_string() +
  ",\"total_citations\":" +
  rep.total_citations.to_string() +
  ",\"verified_citations\":" +
  rep.verified_citations.to_string() +
  ",\"failed_citations\":" +
  rep.failed_citations.to_string() +
  ",\"unverifiable_citations\":" +
  rep.unverifiable_citations.to_string() +
  ",\"findings\":" +
  render_findings_json(rep.findings) +
  "}"
}

///|
pub fn render_batch_report_json(rep : MoonTraceBatchReport) -> String {
  let b = StringBuilder()
  b.write_string("{")
  b.write_string("\"traces\":" + rep.traces.to_string())
  b.write_string(",\"spans\":" + rep.spans.to_string())
  b.write_string(",\"unique_trace_ids\":" + rep.unique_trace_ids.to_string())
  b.write_string(
    ",\"unique_local_span_ids\":" + rep.unique_local_span_ids.to_string(),
  )
  b.write_string(
    ",\"false_cross_trace_dups\":" + rep.false_cross_trace_dups.to_string(),
  )
  b.write_string(",\"scoped_mapping\":{")
  b.write_string(
    "\"unique_scoped_ids\":" + rep.scoped_mapping.unique_scoped_ids.to_string(),
  )
  b.write_string(
    ",\"scoped_id_collisions\":" +
    rep.scoped_mapping.scoped_id_collisions.to_string(),
  )
  b.write_string(
    ",\"cross_trace_local_id_reuses\":" +
    rep.scoped_mapping.cross_trace_local_id_reuses.to_string(),
  )
  b.write_string(
    ",\"within_trace_dup_span_ids\":" +
    rep.scoped_mapping.within_trace_dup_span_ids.to_string(),
  )
  b.write_string(
    ",\"dup_trace_ids\":" + rep.scoped_mapping.dup_trace_ids.to_string(),
  )
  b.write_string(
    ",\"reverse_mapping_verified\":" +
    (if rep.scoped_mapping.reverse_mapping_verified { "true" } else { "false" }) +
    "}",
  )
  b.write_string(",\"span_kinds\":{")
  b.write_string("\"root\":" + rep.root_spans.to_string())
  b.write_string(",\"tool\":" + rep.tool_spans.to_string())
  b.write_string(",\"generic\":" + rep.generic_spans.to_string() + "}")
  b.write_string(",\"multi_root_spans\":" + rep.multi_root_spans.to_string())
  b.write_string(",\"running_spans\":" + rep.running_spans.to_string())
  b.write_string(",\"skipped_spans\":" + rep.skipped_spans.to_string())
  b.write_string(",\"missing_end_spans\":" + rep.missing_end_spans.to_string())
  b.write_string(",\"incomplete_spans\":" + rep.incomplete_spans.to_string())
  b.write_string(
    ",\"unknown_extension_fields\":" + rep.unknown_extension_fields.to_string(),
  )
  b.write_string(",\"root_end_delta_ms\":{")
  b.write_string("\"0\":" + rep.delta_0ms.to_string())
  b.write_string(",\"1\":" + rep.delta_1ms.to_string())
  b.write_string(",\"other\":" + rep.delta_other.to_string() + "}")
  b.write_string(",\"dup_span_keys\":" + rep.dup_span_keys.to_string())
  b.write_string(",\"structure_verdict\":\"" + rep.structure_verdict + "\"")
  b.write_string(",\"privacy_verdict\":\"" + rep.privacy_verdict + "\"")
  b.write_string(",\"overall_verdict\":\"" + rep.overall_verdict + "\"")
  b.write_string(",\"action\":\"" + rep.action + "\"")
  b.write_string(
    ",\"publishable\":" + (if rep.publishable { "true" } else { "false" }),
  )
  b.write_string(
    ",\"answer_provenance\":{\"status\":\"" +
    rep.answer_provenance_status +
    "\",\"not_applicable\":" +
    (if rep.answer_provenance_not_applicable { "true" } else { "false" }) +
    "}",
  )
  b.write_string(",\"privacy\":{")
  b.write_string(
    "\"strings_scanned\":" + rep.privacy.strings_scanned.to_string(),
  )
  b.write_string(
    ",\"utf8_bytes_scanned\":" + rep.privacy.utf8_bytes_scanned.to_string(),
  )
  b.write_string(
    ",\"skipped_utf8_bytes\":" + rep.privacy.skipped_utf8_bytes.to_string(),
  )
  b.write_string(",\"ip_leaks\":" + rep.privacy.ip_leaks.to_string())
  b.write_string(",\"email_leaks\":" + rep.privacy.email_leaks.to_string())
  b.write_string(
    ",\"example_emails_observed\":" +
    rep.privacy.example_emails_observed.to_string(),
  )
  b.write_string(",\"path_leaks\":" + rep.privacy.path_leaks.to_string())
  b.write_string(",\"secret_leaks\":" + rep.privacy.secret_leaks.to_string())
  b.write_string(
    ",\"uncertain_redactions\":" + rep.privacy.uncertain_redactions.to_string(),
  )
  b.write_string(",\"by_field_ip\":" + render_int_map(rep.privacy.by_field_ip))
  b.write_string(
    ",\"by_field_email\":" + render_int_map(rep.privacy.by_field_email),
  )
  b.write_string(
    ",\"by_field_example_email\":" +
    render_int_map(rep.privacy.by_field_example_email),
  )
  b.write_string(
    ",\"by_field_path\":" + render_int_map(rep.privacy.by_field_path),
  )
  b.write_string(
    ",\"by_field_secret\":" + render_int_map(rep.privacy.by_field_secret),
  )
  b.write_string(
    ",\"skipped_fields\":" + render_int_map(rep.privacy.skipped_fields),
  )
  b.write_string("}")
  b.write_string(",\"findings\":" + render_findings_json(rep.findings))
  b.write_string("}")
  b.to_string()
}
