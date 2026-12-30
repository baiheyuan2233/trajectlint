///|
/// Pure MoonBit read-only OpenHands Feedback event auditor.
/// - Preserves event source & ordering; NEVER treats `observation` as `user`.
/// - NEVER fabricates citations, timestamps, or success from event order.
/// - NEVER treats feedback labels/polarity as privacy ground truth.
/// - Checks sensitive key-value context directly via `is_core_sensitive_key(k)` without
///   serializing entire nested subtrees or skipping KV checks due to JSON wrapper overhead.
/// - Scans key names for PII/secrets (e.g. emails embedded inside object keys).
/// - Recursively scans unknown event extension fields into `unknown_stats` and sets `incomplete = true`.
/// - Separates `changed` (unique changed items, zero double count on nested KV),
///   `leaf_strings_changed`, `kv_secret_hits`, `key_name_hits`, `skipped_context`,
///   `unknown_extension_fields`, and `unauditable`.
/// - Deduplicates `with_citations` per event when both `citations` and `cited_call_ids` exist.
/// - Strictly read-only and zero raw echo.

///|
pub(all) struct FieldStats {
  mut nonempty_strings : Int32
  mut scanned : Int32
  mut changed : Int32
  mut leaf_strings_changed : Int32
  mut kv_secret_hits : Int32
  mut key_name_hits : Int32
  mut skipped_large : Int32
  mut skipped_context : Int32
  mut suspected_encoded : Int32
  mut uncertain : Int32
  mut utf8_bytes_scanned : Int32
  mut utf8_bytes_skipped : Int32
  mut non_idempotent : Int32
}

///|
pub(all) struct OpenHandsReport {
  rows : Int32
  events : Int32
  action_events : Int32
  observation_events : Int32
  with_timestamp : Int32
  missing_timestamp : Int32
  with_timezone : Int32
  unknown_timezone : Int32
  with_citations : Int32
  with_delivery : Int32
  nonempty_strings : Int32
  scanned : Int32
  changed : Int32
  leaf_strings_changed : Int32
  kv_secret_hits : Int32
  key_name_hits : Int32
  rows_changed : Int32
  skipped_large : Int32
  skipped_context : Int32
  rows_skipped_large : Int32
  unknown_extension_fields : Int32
  dup_key_rows : Int32
  suspected_encoded_not_decoded : Int32
  uncertain_boundaries : Int32
  utf8_bytes_scanned : Int32
  utf8_bytes_skipped : Int32
  non_idempotent : Int32
  max_field_bytes : Int32
  unauditable : Bool
  incomplete : Bool
  privacy_verdict : String // "GO" | "HOLD" | "UNAUDITABLE"
  publishable : Bool
  answer_provenance : String // "unavailable"
  content_stats : FieldStats
  message_stats : FieldStats
  extras_stats : FieldStats
  unknown_stats : FieldStats
}

///|
fn new_field_stats() -> FieldStats {
  {
    nonempty_strings: 0,
    scanned: 0,
    changed: 0,
    leaf_strings_changed: 0,
    kv_secret_hits: 0,
    key_name_hits: 0,
    skipped_large: 0,
    skipped_context: 0,
    suspected_encoded: 0,
    uncertain: 0,
    utf8_bytes_scanned: 0,
    utf8_bytes_skipped: 0,
    non_idempotent: 0,
  }
}

///|
fn json_escape(s : String) -> String {
  let b = StringBuilder()
  let chars = s.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if c == '"' {
      b.write_string("\\\"")
    } else if c == '\\' {
      b.write_string("\\\\")
    } else if c == '\n' {
      b.write_string("\\n")
    } else if c == '\r' {
      b.write_string("\\r")
    } else if c == '\t' {
      b.write_string("\\t")
    } else if c.to_int() < 0x20 {
      b.write_char(' ')
    } else {
      b.write_char(c)
    }
  }
  b.to_string()
}

///|
fn has_explicit_timezone(ts : String) -> Bool {
  let n = ts.length()
  if n == 0 {
    return false
  }
  let chars = ts.to_array()
  if chars[n - 1] == 'Z' || chars[n - 1] == 'z' {
    return true
  }
  if n >= 6 {
    let s = chars[n - 6]
    if (s == '+' || s == '-') && chars[n - 3] == ':' {
      return true
    }
  }
  if n >= 5 {
    let s = chars[n - 5]
    if (s == '+' || s == '-') &&
      chars[n - 4] >= '0' &&
      chars[n - 4] <= '9' &&
      chars[n - 3] >= '0' &&
      chars[n - 3] <= '9' {
      return true
    }
  }
  false
}

///|
fn is_known_event_key(k : String) -> Bool {
  k == "id" ||
  k == "action" ||
  k == "observation" ||
  k == "source" ||
  k == "timestamp" ||
  k == "content" ||
  k == "message" ||
  k == "extras" ||
  k == "args" ||
  k == "cause" ||
  k == "timeout" ||
  k == "tool_call_metadata" ||
  k == "llm_metrics" ||
  k == "citations" ||
  k == "cited_call_ids" ||
  k == "delivered_at"
}

///|
/// Reuse core sensitive-key grammar via tiny O(|k|) probe without wrapping large values.
fn is_core_sensitive_key(k : String) -> Bool {
  if k == "" {
    return false
  }
  let probe = "{\"" + json_escape(k) + "\":\"probe_secret_val_99\"}"
  @tl.find_secret_leaks(probe).length() > 0
}

///|
/// Check whether a leaf value under a known sensitive key represents a real secret
/// (reusing core placeholder rules for short strings; any non-empty string > 64 bytes is non-placeholder).
fn is_sensitive_leaf_string(key : String, val : String) -> Bool {
  if val.trim().to_owned() == "" {
    return false
  }
  if val.length() > 64 {
    return true
  }
  let probe = "{\"" + json_escape(key) + "\":\"" + json_escape(val) + "\"}"
  @tl.find_secret_leaks(probe).length() > 0
}

///|
/// Conservatively flag suspected base64 / data-URI blobs without claiming decoded.
fn looks_suspected_encoded(s : String) -> Bool {
  if s.has_prefix("data:") && s.contains(";base64,") {
    return true
  }
  if s.length() < 256 {
    return false
  }
  let chars = s.to_array()
  let sample = if chars.length() < 512 { chars.length() } else { 512 }
  let mut b64_ok = 0
  for i = 0; i < sample; i = i + 1 {
    let c = chars[i]
    if (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '+' ||
      c == '/' ||
      c == '=' ||
      c == '_' ||
      c == '-' {
      b64_ok = b64_ok + 1
    }
  }
  b64_ok * 100 >= sample * 98
}

///|
fn scan_key_name(
  fs : FieldStats,
  key : String,
  max_field_bytes : Int32,
) -> Unit {
  if key == "" {
    return
  }
  let kb = @tl.utf8_byte_len(key)
  if kb > max_field_bytes {
    fs.skipped_context = fs.skipped_context + 1
    fs.utf8_bytes_skipped = fs.utf8_bytes_skipped + kb
    return
  }
  if @tl.redact_sensitive(key) != key || @tl.has_uncertain_redaction(key) {
    fs.key_name_hits = fs.key_name_hits + 1
    fs.changed = fs.changed + 1
  }
}

///|
fn scan_string_value(
  fs : FieldStats,
  text : String,
  max_field_bytes : Int32,
  sensitive_key_context : String?,
) -> Unit {
  if text == "" {
    return
  }
  fs.nonempty_strings = fs.nonempty_strings + 1
  let nbytes = @tl.utf8_byte_len(text)
  if nbytes > max_field_bytes {
    fs.skipped_large = fs.skipped_large + 1
    if sensitive_key_context is Some(_) {
      fs.skipped_context = fs.skipped_context + 1
    }
    fs.utf8_bytes_skipped = fs.utf8_bytes_skipped + nbytes
    if looks_suspected_encoded(text) {
      fs.suspected_encoded = fs.suspected_encoded + 1
    }
    return
  }
  if looks_suspected_encoded(text) {
    fs.suspected_encoded = fs.suspected_encoded + 1
  }
  fs.scanned = fs.scanned + 1
  fs.utf8_bytes_scanned = fs.utf8_bytes_scanned + nbytes
  let out = @tl.redact_sensitive(text)
  let leaf_hit = out != text
  if leaf_hit {
    fs.leaf_strings_changed = fs.leaf_strings_changed + 1
    if @tl.redact_sensitive(out) != out {
      fs.non_idempotent = fs.non_idempotent + 1
    }
  }
  let kv_hit = match sensitive_key_context {
    Some(k) => is_sensitive_leaf_string(k, text)
    None => false
  }
  if kv_hit {
    fs.kv_secret_hits = fs.kv_secret_hits + 1
  }
  // Count each unique changed leaf at most ONCE (fixes nested-key double counting!)
  if leaf_hit || kv_hit {
    fs.changed = fs.changed + 1
  }
  if @tl.has_uncertain_redaction(text) {
    fs.uncertain = fs.uncertain + 1
  }
}

///|
fn scan_json_field(
  fs : FieldStats,
  val : Json,
  max_field_bytes : Int32,
  sensitive_key_context : String?,
) -> Unit {
  match val {
    Null | True | False => ()
    Number(_, ..) =>
      match sensitive_key_context {
        Some(_) => {
          fs.kv_secret_hits = fs.kv_secret_hits + 1
          fs.changed = fs.changed + 1
        }
        None => ()
      }
    String(s) =>
      scan_string_value(fs, s, max_field_bytes, sensitive_key_context)
    Array(arr) =>
      for i = 0; i < arr.length(); i = i + 1 {
        scan_json_field(fs, arr[i], max_field_bytes, sensitive_key_context)
      }
    Object(obj) =>
      for k, v in obj {
        // Scan object key name itself for emails/IPs/paths/secrets
        scan_key_name(fs, k, max_field_bytes)
        let sens_ctx : String? = if is_core_sensitive_key(k) {
          Some(k)
        } else {
          None
        }
        scan_json_field(fs, v, max_field_bytes, sens_ctx)
      }
  }
}

///|
/// Audit a single OpenHands JSON string or JSONL batch read-only with configurable `max_field_bytes`.
pub fn audit_openhands(
  input : String,
  max_field_bytes : Int32,
) -> Result[OpenHandsReport, String] {
  let clean_input = if input.length() > 0 &&
    input.code_unit_at(0).to_int() == 0xFEFF {
    input.clamped_view(start=1).to_owned()
  } else {
    input
  }
  let trimmed = clean_input.trim().to_owned()
  let rows_json : Array[Json] = []
  let mut dup_key_rows = 0
  if trimmed == "" {
    return Err("empty OpenHands input")
  }
  if trimmed.has_prefix("[") {
    match @tl.check_no_duplicate_json_keys(trimmed) {
      Ok(_) => {
        let parsed = @json.parse(trimmed) catch {
          _ => return Err("invalid JSON array")
        }
        match parsed {
          Array(arr) =>
            for i = 0; i < arr.length(); i = i + 1 {
              rows_json.push(arr[i])
            }
          _ => return Err("expected JSON array")
        }
      }
      Err(_) => dup_key_rows = 1
    }
  } else {
    for line in trimmed.split("\n") {
      let l = line.trim().to_owned()
      if l == "" {
        continue
      }
      match @tl.check_no_duplicate_json_keys(l) {
        Ok(_) => {
          let parsed = @json.parse(l) catch {
            _ => return Err("invalid JSON line")
          }
          rows_json.push(parsed)
        }
        Err(_) => dup_key_rows = dup_key_rows + 1
      }
    }
  }

  let content_stats = new_field_stats()
  let message_stats = new_field_stats()
  let extras_stats = new_field_stats()
  let unknown_stats = new_field_stats()
  let mut events = 0
  let mut action_events = 0
  let mut observation_events = 0
  let mut with_timestamp = 0
  let mut missing_timestamp = 0
  let mut with_timezone = 0
  let mut unknown_timezone = 0
  let mut with_citations = 0
  let mut with_delivery = 0
  let mut rows_changed = 0
  let mut rows_skipped_large = 0
  let mut unknown_extension_fields = 0

  for ri = 0; ri < rows_json.length(); ri = ri + 1 {
    let ro = match rows_json[ri] {
      Object(m) => m
      _ => return Err("OpenHands record must be a JSON object")
    }
    let traj = match ro.get("trajectory") {
      Some(Array(arr)) => arr
      _ => return Err("OpenHands record missing trajectory array")
    }
    let pre_changed = content_stats.changed +
      message_stats.changed +
      extras_stats.changed +
      unknown_stats.changed
    let pre_skipped = content_stats.skipped_large +
      message_stats.skipped_large +
      extras_stats.skipped_large +
      unknown_stats.skipped_large
    for ei = 0; ei < traj.length(); ei = ei + 1 {
      let eo = match traj[ei] {
        Object(m) => m
        _ => continue
      }
      events = events + 1
      match eo.get("action") {
        Some(String(s)) => if s != "" { action_events = action_events + 1 }
        _ => ()
      }
      match eo.get("observation") {
        Some(String(s)) =>
          if s != "" {
            observation_events = observation_events + 1
          }
        _ => ()
      }
      match eo.get("timestamp") {
        Some(String(ts)) =>
          if ts != "" {
            with_timestamp = with_timestamp + 1
            if has_explicit_timezone(ts) {
              with_timezone = with_timezone + 1
            } else {
              unknown_timezone = unknown_timezone + 1
            }
          } else {
            missing_timestamp = missing_timestamp + 1
          }
        _ => missing_timestamp = missing_timestamp + 1
      }
      // Deduplicate citation presence per event (fixes two-citation-forms double count!)
      let mut ev_has_cit = false
      match eo.get("citations") {
        Some(Array(ca)) => if ca.length() > 0 { ev_has_cit = true }
        _ => ()
      }
      match eo.get("cited_call_ids") {
        Some(Array(ca)) => if ca.length() > 0 { ev_has_cit = true }
        _ => ()
      }
      if ev_has_cit {
        with_citations = with_citations + 1
      }
      match eo.get("delivered_at") {
        Some(String(d)) => if d != "" { with_delivery = with_delivery + 1 }
        _ => ()
      }
      match eo.get("content") {
        Some(v) => scan_json_field(content_stats, v, max_field_bytes, None)
        None => ()
      }
      match eo.get("message") {
        Some(v) => scan_json_field(message_stats, v, max_field_bytes, None)
        None => ()
      }
      match eo.get("extras") {
        Some(v) => scan_json_field(extras_stats, v, max_field_bytes, None)
        None => ()
      }
      // Unknown event keys: never silently ignore! Scan both key name and subtree.
      for ek, ev_val in eo {
        if !is_known_event_key(ek) {
          unknown_extension_fields = unknown_extension_fields + 1
          scan_key_name(unknown_stats, ek, max_field_bytes)
          let sens_ctx : String? = if is_core_sensitive_key(ek) {
            Some(ek)
          } else {
            None
          }
          scan_json_field(unknown_stats, ev_val, max_field_bytes, sens_ctx)
        }
      }
    }
    let post_changed = content_stats.changed +
      message_stats.changed +
      extras_stats.changed +
      unknown_stats.changed
    let post_skipped = content_stats.skipped_large +
      message_stats.skipped_large +
      extras_stats.skipped_large +
      unknown_stats.skipped_large
    if post_changed > pre_changed {
      rows_changed = rows_changed + 1
    }
    if post_skipped > pre_skipped {
      rows_skipped_large = rows_skipped_large + 1
    }
  }

  let nonempty = content_stats.nonempty_strings +
    message_stats.nonempty_strings +
    extras_stats.nonempty_strings +
    unknown_stats.nonempty_strings
  let scanned = content_stats.scanned +
    message_stats.scanned +
    extras_stats.scanned +
    unknown_stats.scanned
  let changed = content_stats.changed +
    message_stats.changed +
    extras_stats.changed +
    unknown_stats.changed
  let leaf_strings_changed = content_stats.leaf_strings_changed +
    message_stats.leaf_strings_changed +
    extras_stats.leaf_strings_changed +
    unknown_stats.leaf_strings_changed
  let kv_secret_hits = content_stats.kv_secret_hits +
    message_stats.kv_secret_hits +
    extras_stats.kv_secret_hits +
    unknown_stats.kv_secret_hits
  let key_name_hits = content_stats.key_name_hits +
    message_stats.key_name_hits +
    extras_stats.key_name_hits +
    unknown_stats.key_name_hits
  let skipped_large = content_stats.skipped_large +
    message_stats.skipped_large +
    extras_stats.skipped_large +
    unknown_stats.skipped_large
  let skipped_context = content_stats.skipped_context +
    message_stats.skipped_context +
    extras_stats.skipped_context +
    unknown_stats.skipped_context
  let suspected_encoded = content_stats.suspected_encoded +
    message_stats.suspected_encoded +
    extras_stats.suspected_encoded +
    unknown_stats.suspected_encoded
  let uncertain = content_stats.uncertain +
    message_stats.uncertain +
    extras_stats.uncertain +
    unknown_stats.uncertain
  let bytes_scanned = content_stats.utf8_bytes_scanned +
    message_stats.utf8_bytes_scanned +
    extras_stats.utf8_bytes_scanned +
    unknown_stats.utf8_bytes_scanned
  let bytes_skipped = content_stats.utf8_bytes_skipped +
    message_stats.utf8_bytes_skipped +
    extras_stats.utf8_bytes_skipped +
    unknown_stats.utf8_bytes_skipped
  let non_idemp = content_stats.non_idempotent +
    message_stats.non_idempotent +
    extras_stats.non_idempotent +
    unknown_stats.non_idempotent

  let unauditable = (events == 0 && dup_key_rows == 0) ||
    (rows_json.length() == 0 && dup_key_rows > 0) ||
    (
      nonempty == 0 &&
      unknown_extension_fields == 0 &&
      key_name_hits == 0 &&
      kv_secret_hits == 0 &&
      dup_key_rows == 0
    )
  let incomplete = unauditable ||
    dup_key_rows > 0 ||
    skipped_large > 0 ||
    skipped_context > 0 ||
    uncertain > 0 ||
    unknown_extension_fields > 0
  let privacy_verdict = if unauditable {
    "UNAUDITABLE"
  } else if changed > 0 || incomplete {
    "HOLD"
  } else {
    "GO"
  }
  let answer_provenance = if with_citations == 0 ||
    with_delivery == 0 ||
    with_timezone == 0 {
    "unavailable"
  } else {
    "partial_requires_sidecar_verification"
  }

  Ok({
    rows: rows_json.length(),
    events,
    action_events,
    observation_events,
    with_timestamp,
    missing_timestamp,
    with_timezone,
    unknown_timezone,
    with_citations,
    with_delivery,
    nonempty_strings: nonempty,
    scanned,
    changed,
    leaf_strings_changed,
    kv_secret_hits,
    key_name_hits,
    rows_changed,
    skipped_large,
    skipped_context,
    rows_skipped_large,
    unknown_extension_fields,
    dup_key_rows,
    suspected_encoded_not_decoded: suspected_encoded,
    uncertain_boundaries: uncertain,
    utf8_bytes_scanned: bytes_scanned,
    utf8_bytes_skipped: bytes_skipped,
    non_idempotent: non_idemp,
    max_field_bytes,
    unauditable,
    incomplete,
    privacy_verdict,
    publishable: false,
    answer_provenance,
    content_stats,
    message_stats,
    extras_stats,
    unknown_stats,
  })
}

///|
fn render_field_stats(fs : FieldStats) -> String {
  "{\"scanned\":" +
  fs.scanned.to_string() +
  ",\"changed\":" +
  fs.changed.to_string() +
  ",\"leaf_strings_changed\":" +
  fs.leaf_strings_changed.to_string() +
  ",\"kv_secret_hits\":" +
  fs.kv_secret_hits.to_string() +
  ",\"key_name_hits\":" +
  fs.key_name_hits.to_string() +
  ",\"skipped_large\":" +
  fs.skipped_large.to_string() +
  ",\"skipped_context\":" +
  fs.skipped_context.to_string() +
  ",\"suspected_encoded\":" +
  fs.suspected_encoded.to_string() +
  ",\"uncertain\":" +
  fs.uncertain.to_string() +
  ",\"utf8_bytes_scanned\":" +
  fs.utf8_bytes_scanned.to_string() +
  ",\"utf8_bytes_skipped\":" +
  fs.utf8_bytes_skipped.to_string() +
  ",\"non_idempotent\":" +
  fs.non_idempotent.to_string() +
  "}"
}

///|
pub fn render_openhands_json(r : OpenHandsReport) -> String {
  "{\"rows\":" +
  r.rows.to_string() +
  ",\"events\":" +
  r.events.to_string() +
  ",\"action\":" +
  r.action_events.to_string() +
  ",\"observation\":" +
  r.observation_events.to_string() +
  ",\"with_timestamp\":" +
  r.with_timestamp.to_string() +
  ",\"missing_timestamp\":" +
  r.missing_timestamp.to_string() +
  ",\"with_timezone\":" +
  r.with_timezone.to_string() +
  ",\"unknown_timezone\":" +
  r.unknown_timezone.to_string() +
  ",\"with_citations\":" +
  r.with_citations.to_string() +
  ",\"with_delivery\":" +
  r.with_delivery.to_string() +
  ",\"nonempty_strings\":" +
  r.nonempty_strings.to_string() +
  ",\"scanned\":" +
  r.scanned.to_string() +
  ",\"changed\":" +
  r.changed.to_string() +
  ",\"leaf_strings_changed\":" +
  r.leaf_strings_changed.to_string() +
  ",\"kv_secret_hits\":" +
  r.kv_secret_hits.to_string() +
  ",\"key_name_hits\":" +
  r.key_name_hits.to_string() +
  ",\"rows_changed\":" +
  r.rows_changed.to_string() +
  ",\"skipped_large\":" +
  r.skipped_large.to_string() +
  ",\"skipped_context\":" +
  r.skipped_context.to_string() +
  ",\"rows_skipped_large\":" +
  r.rows_skipped_large.to_string() +
  ",\"unknown_extension_fields\":" +
  r.unknown_extension_fields.to_string() +
  ",\"dup_key_rows\":" +
  r.dup_key_rows.to_string() +
  ",\"suspected_encoded_not_decoded\":" +
  r.suspected_encoded_not_decoded.to_string() +
  ",\"uncertain_boundaries\":" +
  r.uncertain_boundaries.to_string() +
  ",\"utf8_bytes_scanned\":" +
  r.utf8_bytes_scanned.to_string() +
  ",\"utf8_bytes_skipped\":" +
  r.utf8_bytes_skipped.to_string() +
  ",\"non_idempotent\":" +
  r.non_idempotent.to_string() +
  ",\"max_field_bytes\":" +
  r.max_field_bytes.to_string() +
  ",\"unauditable\":" +
  (if r.unauditable { "true" } else { "false" }) +
  ",\"incomplete\":" +
  (if r.incomplete { "true" } else { "false" }) +
  ",\"privacy_verdict\":\"" +
  r.privacy_verdict +
  "\",\"publishable\":" +
  (if r.publishable { "true" } else { "false" }) +
  ",\"answer_provenance\":\"" +
  r.answer_provenance +
  "\",\"by_field\":{\"content\":" +
  render_field_stats(r.content_stats) +
  ",\"message\":" +
  render_field_stats(r.message_stats) +
  ",\"extras\":" +
  render_field_stats(r.extras_stats) +
  ",\"unknown\":" +
  render_field_stats(r.unknown_stats) +
  "}}"
}
