///|
#derive(Debug)
pub suberror InputError {
  InvalidInput(String)
}

///|
pub(all) enum UnixTimeUnit {
  Milliseconds
  Seconds
}

///|
#derive(Debug, ToJson)
pub(all) struct TrackIssue {
  record : Int32
  reason : String
  values : Array[String]
}

///|
pub(all) struct TrackInput {
  observations : Array[Observation]
  source_records : Array[Int32]
  issues : Array[TrackIssue]
}

///|
fn read_timestamp(input : String, place : String) -> Int64? raise InputError {
  let value = input.trim().to_owned()
  if value == "" {
    return None
  }
  if value.length() < 20 {
    raise InvalidInput(place + ": expected a timestamp with timezone")
  }
  let n = value.length()
  let (body, offset) = if value.has_suffix("Z") {
    (value[:n - 1].to_owned(), 0)
  } else {
    let sign = value[n - 6]
    if (sign != '+' && sign != '-') || value[n - 3] != ':' {
      raise InvalidInput(place + ": expected a timezone")
    }
    let hours = @string.parse_int(value[n - 5:n - 3]) catch {
      _ => raise InvalidInput(place + ": bad timezone hours")
    }
    let minutes = @string.parse_int(value[n - 2:]) catch {
      _ => raise InvalidInput(place + ": bad timezone minutes")
    }
    if hours < 0 || hours > 23 || minutes < 0 || minutes > 59 {
      raise InvalidInput(place + ": invalid timezone")
    }
    (
      value[:n - 6].to_owned(),
      (hours * 3600 + minutes * 60) * (if sign == '-' { -1 } else { 1 }),
    )
  }
  let dt : @time.PlainDateTime = @string.FromStr::from_str(body) catch {
    _ => raise InvalidInput(place + ": invalid timestamp " + value)
  }
  Some(
    (dt.to_unix_second() - offset.to_int64()) * 1000L +
    (dt.nanosecond() / 1000000).to_int64(),
  )
}

///|
/// Read recorded tracks from GPX 1.0 or 1.1. Times without a usable UTC offset
/// remain available in the diagnostics and do not constrain the affected legs.
pub fn read_gpx_report(input : String) -> TrackInput raise InputError {
  let document = match @gpx.parse_gpx_any(input) {
    Ok(value) => value
    Err(errors) => raise InvalidInput(@gpx.format_diagnostics(errors))
  }
  let observations : Array[Observation] = []
  let source_records : Array[Int32] = []
  let issues : Array[TrackIssue] = []
  let mut number = 0
  for track in document.tracks {
    for segment in track.segments {
      for point in segment.points {
        let record = observations.length() + 1
        let time_ms = match point.time {
          Some(value) =>
            read_timestamp(value, "") catch {
              _ => {
                issues.push({
                  record,
                  reason: "GPX time could not be converted to UTC",
                  values: [value],
                })
                None
              }
            }
          None => None
        }
        source_records.push(record)
        observations.push({
          point: { lon: point.lon.to_double(), lat: point.lat.to_double(), },
          time_ms,
          segment: number,
        })
      }
      number += 1
    }
  }
  guard !observations.is_empty() else {
    raise InvalidInput("GPX has no track points")
  }
  { observations, source_records, issues, }
}

///|
pub fn read_gpx(input : String) -> Array[Observation] raise InputError {
  read_gpx_report(input).observations
}

///|
fn csv_rows(input : String) -> Array[Array[String]] raise InputError {
  let text = if input.has_prefix("\uFEFF") {
    input[1:].to_owned()
  } else {
    input
  }
  let rows : Array[Array[String]] = []
  let mut row : Array[String] = []
  let mut field = StringBuilder()
  let mut state = 0 // unquoted, inside quotes, or immediately after a closing quote
  let mut i = 0
  let mut has_field = false
  while i < text.length() {
    let ch = text[i]
    if state == 1 {
      if ch == '"' {
        if i + 1 < text.length() && text[i + 1] == '"' {
          field.write_char('"')
          i += 1
        } else {
          state = 2
        }
      } else {
        field.write_view(text[i:i + 1])
      }
    } else if ch == ',' || ch == '\n' || ch == '\r' {
      row.push(field.to_string())
      field = StringBuilder()
      state = 0
      has_field = false
      if ch != ',' {
        if ch == '\r' && i + 1 < text.length() && text[i + 1] == '\n' {
          i += 1
        }
        if row.length() != 1 || row[0] != "" {
          rows.push(row)
        }
        row = []
      }
    } else if ch == '"' && !has_field && state == 0 {
      state = 1
      has_field = true
    } else {
      if state == 2 || ch == '"' {
        raise InvalidInput("invalid CSV quoting at record \{rows.length() + 1}")
      }
      field.write_view(text[i:i + 1])
      has_field = true
    }
    i += 1
  }
  if state == 1 {
    raise InvalidInput("unclosed CSV quote")
  }
  if has_field || !row.is_empty() {
    row.push(field.to_string())
    rows.push(row)
  }
  rows
}

///|
fn csv_timestamp(
  input : String,
  unit : UnixTimeUnit,
) -> Int64? raise InputError {
  let value = input.trim()
  let digits = if value.has_prefix("-") || value.has_prefix("+") {
    value[1:]
  } else {
    value
  }
  if !digits.is_empty() && digits.iter().all(ch => ch >= '0' && ch <= '9') {
    let number = @string.FromStr::from_str(value.to_owned()) catch {
      _ => raise InvalidInput("invalid Unix timestamp")
    }
    let factor = match unit {
      Milliseconds => 1L
      Seconds => 1000L
    }
    guard number >= -62135596800000L / factor &&
      number <= 253402300799999L / factor else {
      raise InvalidInput("Unix timestamp out of range")
    }
    return Some(number * factor)
  }
  read_timestamp(value.to_owned(), "time")
}

///|
/// Read the valid observations in a CSV and report the original rows that
/// needed recovery. Bad positions break the track; bad times leave it untimed.
pub fn read_csv_report(
  input : String,
  unix_time_unit~ : UnixTimeUnit = Milliseconds,
) -> TrackInput raise InputError {
  let rows = csv_rows(input)
  guard rows.length() > 1 else {
    raise InvalidInput("CSV needs a header and points")
  }
  let names : Map[String, Int32] = Map([])
  for i, text in rows[0] {
    let name = text.trim().to_owned().to_lower()
    guard !names.contains(name) else {
      raise InvalidInput("duplicate CSV column " + name)
    }
    names[name] = i
  }
  let column = fn(aliases : Array[String]) -> Int32? {
    for name in aliases {
      if names.get(name) is Some(index) {
        return Some(index)
      }
    }
    None
  }
  guard column(["longitude", "lon", "lng"]) is Some(lon) &&
    column(["latitude", "lat"]) is Some(lat) else {
    raise InvalidInput("CSV needs longitude/latitude or lon/lat columns")
  }
  let observations : Array[Observation] = []
  let source_records : Array[Int32] = []
  let issues : Array[TrackIssue] = []
  let mut segment = 0
  let mut prev_segment = ""
  let mut break_before = false
  let time_column = column(["time", "timestamp"])
  for i in 1..<rows.length() {
    let row = rows[i]
    let record = i + 1
    let point = try {
      guard row.length() == rows[0].length() else {
        raise InvalidInput("incorrect field count")
      }
      let coordinate : Coordinate = {
        lon: @string.parse_double(row[lon].trim()) catch {
          _ => raise InvalidInput("invalid longitude")
        },
        lat: @string.parse_double(row[lat].trim()) catch {
          _ => raise InvalidInput("invalid latitude")
        },
      }
      guard coordinate.valid() else {
        raise InvalidInput("coordinate out of range")
      }
      coordinate
    } catch {
      InvalidInput(reason) => {
        issues.push({ record, reason, values: row, })
        break_before = true
        continue
      }
    }
    let tag = match names.get("segment") {
      Some(j) => row[j]
      None => ""
    }
    if !observations.is_empty() && (tag != prev_segment || break_before) {
      segment += 1
    }
    break_before = false
    prev_segment = tag
    let time_ms = match time_column {
      Some(j) =>
        csv_timestamp(row[j], unix_time_unit) catch {
          InvalidInput(reason) => {
            issues.push({ record, reason, values: row, })
            None
          }
        }
      None => None
    }
    source_records.push(record)
    observations.push({ point, time_ms, segment, })
  }
  { observations, source_records, issues, }
}

///|
pub fn read_csv(input : String) -> Array[Observation] raise InputError {
  let report = read_csv_report(input)
  if !report.issues.is_empty() {
    let issue = report.issues[0]
    raise InvalidInput("CSV record \{issue.record}: \{issue.reason}")
  }
  report.observations
}
