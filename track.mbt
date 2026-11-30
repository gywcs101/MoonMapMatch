///|
#derive(Debug)
pub suberror InputError {
  InvalidInput(String)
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
pub fn read_gpx(input : String) -> Array[Observation] raise InputError {
  let document = match @gpx.parse_gpx(input) {
    Ok(value) => value
    Err(errors) => raise InvalidInput(@gpx.format_diagnostics(errors))
  }
  let observations : Array[Observation] = []
  let mut number = 0
  for track in document.tracks {
    for segment in track.segments {
      for point in segment.points {
        let time_ms = match point.time {
          Some(value) =>
            read_timestamp(value, "GPX point \{observations.length() + 1}")
          None => None
        }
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
  observations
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
pub fn read_csv(input : String) -> Array[Observation] raise InputError {
  let rows = csv_rows(input)
  guard rows.length() > 1 else {
    raise InvalidInput("CSV needs a header and points")
  }
  let names : Map[String, Int32] = Map([])
  for i, text in rows[0] {
    let name = text.trim().to_owned()
    guard !names.contains(name) else {
      raise InvalidInput("duplicate CSV column " + name)
    }
    names[name] = i
  }
  guard names.get("longitude") is Some(lon) &&
    names.get("latitude") is Some(lat) else {
    raise InvalidInput("CSV needs longitude and latitude columns")
  }
  let observations : Array[Observation] = []
  let mut segment = 0
  let mut prev_segment = ""
  for i in 1..<rows.length() {
    let row = rows[i]
    let place = "CSV record " + (i + 1).to_string()
    guard row.length() == rows[0].length() else {
      raise InvalidInput(place + ": incorrect field count")
    }
    let point : Coordinate = {
      lon: @string.parse_double(row[lon].trim()) catch {
        _ => raise InvalidInput(place + ": invalid longitude")
      },
      lat: @string.parse_double(row[lat].trim()) catch {
        _ => raise InvalidInput(place + ": invalid latitude")
      },
    }
    guard point.valid() else {
      raise InvalidInput(place + ": coordinate out of range")
    }
    let tag = match names.get("segment") {
      Some(j) => row[j]
      None => ""
    }
    if i > 1 && tag != prev_segment {
      segment += 1
    }
    prev_segment = tag
    let time_ms = match names.get("time") {
      Some(j) => read_timestamp(row[j], place)
      None => None
    }
    observations.push({ point, time_ms, segment, })
  }
  observations
}
