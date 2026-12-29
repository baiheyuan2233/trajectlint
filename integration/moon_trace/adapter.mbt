///|
/// Pure MoonBit offline adapter for `guo-dong-123/moon-trace@0.1.3` JSON/JSONL exports.
/// - Strictly read-only: never writes back raw exports.
/// - Never fabricates answer-level citations from `parent_id`, span order, or `output`.
/// - Projects `(traj_idx, trace_id, span_id)` to deterministic scoped IDs so
///   cross-trace reuse of local span IDs (`span_1`, `span_2`) causes 0 false duplicates.
/// - Never echoes raw `trace_id`, `span_id`, or secret values in findings/JSON reports.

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
  data_strings : Array[String]
  has_non_string_data : Bool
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
  input_str : String
  output_str : String
  error_message : String
  metadata : Array[(String, String)]
  events : Array[MoonTraceEvent]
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
}

///|
pub(all) struct MoonTracePrivacyStats {
  mut strings_scanned : Int32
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
pub(all) struct MoonTraceBatchReport {
  traces : Int32
  spans : Int32
  unique_trace_ids : Int32
  unique_local_span_ids : Int32
  false_cross_trace_dups : Int32
  root_spans : Int32
  tool_spans : Int32
  generic_spans : Int32
  running_spans : Int32
  skipped_spans : Int32
  missing_end_spans : Int32
  delta_0ms : Int32
  delta_1ms : Int32
  delta_other : Int32
  dup_span_keys : Int32
  structure_verdict : String // "GO" | "HOLD"
  privacy_verdict : String // "GO" | "HOLD"
  overall_verdict : String // "GO" | "HOLD"
  publishable : Bool
  answer_provenance_status : String // "unavailable"
  answer_provenance_not_applicable : Bool
  privacy : MoonTracePrivacyStats
  findings : Array[MoonTraceFinding]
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
/// NEVER substitutes current wall-clock time.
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
fn collect_json_strings(
  val : Json,
  out : Array[String],
  field_label : String,
  skipped : Map[String, Int32],
) -> Unit {
  match val {
    String(s) => out.push(s)
    Array(arr) =>
      for i = 0; i < arr.length(); i = i + 1 {
        collect_json_strings(arr[i], out, field_label, skipped)
      }
    Object(obj) =>
      for k, v in obj {
        out.push(k)
        collect_json_strings(v, out, field_label, skipped)
      }
    Null => ()
    Number(_, ..) => inc_map(skipped, field_label + ":number")
    True | False => inc_map(skipped, field_label + ":bool")
  }
}

///|
/// Scan raw JSON text of a trace line to detect duplicate keys inside the top-level `"spans"` object
/// before Map deduplication hides them.
fn count_duplicate_span_keys(raw : String) -> Int32 {
  let chars = raw.to_array()
  let n = chars.length()
  // Find `"spans"` key at depth 1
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

  // Separately count RFC 2606 example emails observed for transparent reporting (never misclassified as private leak)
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
pub fn parse_moon_trace_line(
  line : String,
  trace_idx : Int32,
) -> Result[MoonTraceRecord, String] {
  let dup_keys = count_duplicate_span_keys(line)
  let root_json = @json.parse(line) catch {
    e => return Err("invalid JSON: " + e.to_string())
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
  let spans_obj = match obj.get("spans") {
    Some(Object(m)) => m
    _ => return Err("missing or non-object trace.spans")
  }
  let spans : Array[MoonTraceSpan] = []
  let mut seq = 0
  let dummy_skipped : Map[String, Int32] = Map([])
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
      _ => ""
    }
    let input_str = match so.get("input") {
      Some(String(s)) => s
      Some(Null) => ""
      None => ""
      Some(other) => {
        let tmp : Array[String] = []
        collect_json_strings(other, tmp, "input", dummy_skipped)
        let b = StringBuilder()
        for i = 0; i < tmp.length(); i = i + 1 {
          if i > 0 {
            b.write_char('\n')
          }
          b.write_string(tmp[i])
        }
        b.to_string()
      }
    }
    let output_str = match so.get("output") {
      Some(String(s)) => s
      Some(Null) => ""
      None => ""
      Some(other) => {
        let tmp : Array[String] = []
        collect_json_strings(other, tmp, "output", dummy_skipped)
        let b = StringBuilder()
        for i = 0; i < tmp.length(); i = i + 1 {
          if i > 0 {
            b.write_char('\n')
          }
          b.write_string(tmp[i])
        }
        b.to_string()
      }
    }
    let error_message = match so.get("error_message") {
      Some(String(s)) => s
      _ => ""
    }
    let metadata : Array[(String, String)] = []
    match so.get("metadata") {
      Some(Object(mm)) =>
        for mk, mv in mm {
          match mv {
            String(vs) => metadata.push((mk, vs))
            _ => {
              let tmp : Array[String] = []
              collect_json_strings(mv, tmp, "metadata", dummy_skipped)
              for ti = 0; ti < tmp.length(); ti = ti + 1 {
                metadata.push((mk, tmp[ti]))
              }
            }
          }
        }
      _ => ()
    }
    let events : Array[MoonTraceEvent] = []
    match so.get("events") {
      Some(Array(ea)) =>
        for ei = 0; ei < ea.length(); ei = ei + 1 {
          match ea[ei] {
            Object(eo) => {
              let (ev_ts, _) = parse_ms_field(eo, "timestamp_ms")
              let ev_name = match eo.get("name") {
                Some(String(s)) => s
                _ => ""
              }
              let data_strings : Array[String] = []
              let mut has_non_str = false
              match eo.get("data") {
                Some(String(ds)) => data_strings.push(ds)
                Some(Null) | None => ()
                Some(other) => {
                  has_non_str = true
                  collect_json_strings(
                    other, data_strings, "event_data", dummy_skipped,
                  )
                }
              }
              events.push({
                timestamp_ms: ev_ts,
                name: ev_name,
                data_strings,
                has_non_string_data: has_non_str,
              })
            }
            _ => ()
          }
        }
      _ => ()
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
      input_str,
      output_str,
      error_message,
      metadata,
      events,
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
  })
}

///|
pub fn audit_moon_trace_jsonl(
  jsonl : String,
) -> Result[MoonTraceBatchReport, String] {
  let lines = jsonl.split("\n").collect()
  let unique_trace_ids : Map[String, Bool] = Map([])
  let unique_local_span_ids : Map[String, Bool] = Map([])
  let findings : Array[MoonTraceFinding] = []
  let privacy : MoonTracePrivacyStats = {
    strings_scanned: 0,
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
  let mut running_spans = 0
  let mut skipped_spans = 0
  let mut missing_end_spans = 0
  let mut delta_0ms = 0
  let mut delta_1ms = 0
  let mut delta_other = 0
  let mut dup_span_keys = 0
  let mut has_struct_p0 = false
  let mut has_privacy_p0 = false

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
    unique_trace_ids.set(rec.id, true)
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

    // Scan trace.id for privacy
    scan_string_for_privacy(
      privacy,
      findings,
      rec.trace_idx,
      "trace[" + rec.trace_idx.to_string() + "].id",
      "trace_id",
      rec.id,
    )

    // Trace-level clock skew check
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
      _ => ()
    }

    // Build per-trace span index (scoped to this trace only!)
    let span_by_id : Map[String, MoonTraceSpan] = Map([])
    let seen_local_dup : Map[String, Bool] = Map([])
    for si = 0; si < rec.spans.length(); si = si + 1 {
      let sp = rec.spans[si]
      span_count = span_count + 1
      unique_local_span_ids.set(sp.id, true)
      if span_by_id.contains(sp.id) {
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

      // Status checks
      if sp.status == "Running" {
        running_spans = running_spans + 1
        findings.push({
          rule_id: "MT-SPAN-RUNNING",
          severity: "P1",
          trace_idx: rec.trace_idx,
          location: sloc + ".status",
          message: "Span status is Running (incomplete execution)",
        })
      } else if sp.status == "Skipped" {
        skipped_spans = skipped_spans + 1
        findings.push({
          rule_id: "MT-SPAN-SKIPPED",
          severity: "P1",
          trace_idx: rec.trace_idx,
          location: sloc + ".status",
          message: "Span status is Skipped",
        })
      }

      // Timestamp checks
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
          findings.push({
            rule_id: "MT-MISSING-END",
            severity: "P1",
            trace_idx: rec.trace_idx,
            location: sloc + ".end_time_ms",
            message: "Span is missing end_time_ms",
          })
        }
        _ => ()
      }

      // Read-only privacy audit across ALL span fields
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
      scan_string_for_privacy(
        privacy,
        findings,
        rec.trace_idx,
        sloc + ".input",
        "input",
        sp.input_str,
      )
      scan_string_for_privacy(
        privacy,
        findings,
        rec.trace_idx,
        sloc + ".output",
        "output",
        sp.output_str,
      )
      scan_string_for_privacy(
        privacy,
        findings,
        rec.trace_idx,
        sloc + ".error_message",
        "error_message",
        sp.error_message,
      )
      for mi = 0; mi < sp.metadata.length(); mi = mi + 1 {
        let (mk, mv) = sp.metadata[mi]
        let mloc = sloc + ".metadata[" + (mi + 1).to_string() + "]"
        scan_string_for_privacy(
          privacy,
          findings,
          rec.trace_idx,
          mloc + ".key",
          "metadata_key",
          mk,
        )
        scan_string_for_privacy(
          privacy,
          findings,
          rec.trace_idx,
          mloc + ".value",
          "metadata_value",
          mv,
        )
      }
      for ei = 0; ei < sp.events.length(); ei = ei + 1 {
        let ev = sp.events[ei]
        let eloc = sloc + ".events[" + (ei + 1).to_string() + "]"
        scan_string_for_privacy(
          privacy,
          findings,
          rec.trace_idx,
          eloc + ".name",
          "event_name",
          ev.name,
        )
        for di = 0; di < ev.data_strings.length(); di = di + 1 {
          scan_string_for_privacy(
            privacy,
            findings,
            rec.trace_idx,
            eloc + ".data[" + (di + 1).to_string() + "]",
            "event_data",
            ev.data_strings[di],
          )
        }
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
          // Walk parent chain to detect cycles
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

  if privacy.ip_leaks > 0 ||
    privacy.email_leaks > 0 ||
    privacy.path_leaks > 0 ||
    privacy.secret_leaks > 0 ||
    privacy.uncertain_redactions > 0 {
    has_privacy_p0 = true
  }

  let struct_v = if has_struct_p0 { "HOLD" } else { "GO" }
  let priv_v = if has_privacy_p0 { "HOLD" } else { "GO" }
  let overall_v = if has_struct_p0 || has_privacy_p0 { "HOLD" } else { "GO" }
  let publishable = !has_struct_p0 && !has_privacy_p0

  Ok({
    traces: trace_count,
    spans: span_count,
    unique_trace_ids: unique_trace_ids.length(),
    unique_local_span_ids: unique_local_span_ids.length(),
    false_cross_trace_dups: 0,
    root_spans,
    tool_spans,
    generic_spans,
    running_spans,
    skipped_spans,
    missing_end_spans,
    delta_0ms,
    delta_1ms,
    delta_other,
    dup_span_keys,
    structure_verdict: struct_v,
    privacy_verdict: priv_v,
    overall_verdict: overall_v,
    publishable,
    answer_provenance_status: "unavailable",
    answer_provenance_not_applicable: true,
    privacy,
    findings,
  })
}

///|
/// Explicit sidecar control: audit a Moon Trace paired with explicit user/assistant turns,
/// explicit citations, and delivered_at timestamps via `trajectlint` strict provenance.
/// Raw Moon Trace exports MUST NEVER synthesize this sidecar automatically.

///|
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
  b.write_string(",\"span_kinds\":{")
  b.write_string("\"root\":" + rep.root_spans.to_string())
  b.write_string(",\"tool\":" + rep.tool_spans.to_string())
  b.write_string(",\"generic\":" + rep.generic_spans.to_string() + "}")
  b.write_string(",\"running_spans\":" + rep.running_spans.to_string())
  b.write_string(",\"skipped_spans\":" + rep.skipped_spans.to_string())
  b.write_string(",\"missing_end_spans\":" + rep.missing_end_spans.to_string())
  b.write_string(",\"root_end_delta_ms\":{")
  b.write_string("\"0\":" + rep.delta_0ms.to_string())
  b.write_string(",\"1\":" + rep.delta_1ms.to_string())
  b.write_string(",\"other\":" + rep.delta_other.to_string() + "}")
  b.write_string(",\"dup_span_keys\":" + rep.dup_span_keys.to_string())
  b.write_string(",\"structure_verdict\":\"" + rep.structure_verdict + "\"")
  b.write_string(",\"privacy_verdict\":\"" + rep.privacy_verdict + "\"")
  b.write_string(",\"overall_verdict\":\"" + rep.overall_verdict + "\"")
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
  b.write_string(",\"findings\":[")
  for i = 0; i < rep.findings.length(); i = i + 1 {
    if i > 0 {
      b.write_char(',')
    }
    let f = rep.findings[i]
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
  b.write_string("]}")
  b.to_string()
}
