///|
/// Helper: check if a character is an ASCII decimal digit.
fn is_ascii_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
/// Helper: parse a fixed-width unsigned decimal integer from a Char array slice.
fn parse_uint_slice(chars : Array[Char], start : Int32, len : Int32) -> Int32? {
  if start < 0 || start + len > chars.length() {
    return None
  }
  let mut acc = 0
  for i = 0; i < len; i = i + 1 {
    let c = chars[start + i]
    if !is_ascii_digit(c) {
      return None
    }
    acc = acc * 10 + (c.to_int() - '0'.to_int())
  }
  Some(acc)
}

///|
/// Leap year check (Gregorian calendar).
fn is_leap_year(year : Int32) -> Bool {
  (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

///|
/// Days in a given Gregorian month (1-12).
fn days_in_month(year : Int32, month : Int32) -> Int32 {
  match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if is_leap_year(year) { 29 } else { 28 }
    _ => 0
  }
}

///|
/// Convert Gregorian calendar date (YYYY-MM-DD) to days since Unix epoch (1970-01-01).
/// Uses Howard Hinnant's civil-from-days inverse algorithm (exact for all proleptic dates).
fn days_from_civil(year : Int32, month : Int32, day : Int32) -> Int64 {
  let y = (if month <= 2 { year - 1 } else { year }).to_int64()
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let m = month.to_int64()
  let d = day.to_int64()
  let doy = (153L * (m + (if m > 2L { -3L } else { 9L })) + 2L) / 5L + d - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
/// Parse an RFC 3339 / ISO-8601 UTC or offset timestamp into Unix epoch milliseconds.
/// Examples:
/// - "2026-12-28T15:44:20Z"
/// - "2026-12-28T15:44:20.225Z"
/// - "2026-12-28T23:44:20+08:00"
pub fn parse_iso8601_ms(ts : String) -> Result[Int64, String] {
  let chars = ts.to_array()
  let n = chars.length()
  if n < 20 {
    return Err("timestamp too short: " + ts)
  }
  if chars[4] != '-' ||
    chars[7] != '-' ||
    (chars[10] != 'T' && chars[10] != 't' && chars[10] != ' ') ||
    chars[13] != ':' ||
    chars[16] != ':' {
    return Err("invalid ISO-8601 separators: " + ts)
  }
  let year = match parse_uint_slice(chars, 0, 4) {
    Some(v) => v
    None => return Err("invalid year: " + ts)
  }
  let month = match parse_uint_slice(chars, 5, 2) {
    Some(v) => v
    None => return Err("invalid month: " + ts)
  }
  let day = match parse_uint_slice(chars, 8, 2) {
    Some(v) => v
    None => return Err("invalid day: " + ts)
  }
  let hour = match parse_uint_slice(chars, 11, 2) {
    Some(v) => v
    None => return Err("invalid hour: " + ts)
  }
  let minute = match parse_uint_slice(chars, 14, 2) {
    Some(v) => v
    None => return Err("invalid minute: " + ts)
  }
  let second = match parse_uint_slice(chars, 17, 2) {
    Some(v) => v
    None => return Err("invalid second: " + ts)
  }
  if month < 1 || month > 12 {
    return Err("month out of range: " + ts)
  }
  let max_day = days_in_month(year, month)
  if day < 1 || day > max_day {
    return Err("day out of range: " + ts)
  }
  if hour > 23 || minute > 59 || second > 60 {
    return Err("time component out of range: " + ts)
  }

  // Optional fractional seconds (.sss...)
  let mut idx = 19
  let mut ms = 0
  if idx < n && chars[idx] == '.' {
    idx = idx + 1
    let mut frac_digits = 0
    let mut weight = 100
    while idx < n && is_ascii_digit(chars[idx]) {
      if weight > 0 {
        ms = ms + (chars[idx].to_int() - '0'.to_int()) * weight
        weight = weight / 10
      }
      frac_digits = frac_digits + 1
      idx = idx + 1
    }
    if frac_digits == 0 {
      return Err("empty fractional seconds: " + ts)
    }
  }

  // Timezone designator: Z / z / +HH:MM / -HH:MM
  if idx >= n {
    return Err("missing timezone suffix: " + ts)
  }
  let mut tz_offset_ms = 0L
  let tz_char = chars[idx]
  if tz_char == 'Z' || tz_char == 'z' {
    if idx + 1 != n {
      return Err("trailing characters after Z: " + ts)
    }
  } else if tz_char == '+' || tz_char == '-' {
    if idx + 6 != n || chars[idx + 3] != ':' {
      return Err("invalid timezone offset format: " + ts)
    }
    let tz_h = match parse_uint_slice(chars, idx + 1, 2) {
      Some(v) => v
      None => return Err("invalid timezone hour: " + ts)
    }
    let tz_m = match parse_uint_slice(chars, idx + 4, 2) {
      Some(v) => v
      None => return Err("invalid timezone minute: " + ts)
    }
    if tz_h > 23 || tz_m > 59 {
      return Err("timezone offset out of range: " + ts)
    }
    let sign = if tz_char == '+' { 1L } else { -1L }
    tz_offset_ms = sign *
      (tz_h.to_int64() * 3600L + tz_m.to_int64() * 60L) *
      1000L
  } else {
    return Err("invalid timezone designator: " + ts)
  }

  let days = days_from_civil(year, month, day)
  let secs = days * 86400L +
    hour.to_int64() * 3600L +
    minute.to_int64() * 60L +
    second.to_int64()
  Ok(secs * 1000L + ms.to_int64() - tz_offset_ms)
}
