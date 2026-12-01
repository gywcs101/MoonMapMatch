///|
#derive(Debug, FromJson, ToJson)
pub(all) struct WeekWindow {
  // Monday = 0, Sunday = 6. End is exclusive.
  weekdays : Array[Int32]
  start_minute : Int32
  end_minute : Int32
}

///|
#derive(Debug, FromJson, ToJson)
pub(all) struct ScheduledTurn {
  rule : TurnRule
  window : WeekWindow
  active_during : Bool
  static_rule_index : Int32?
  relation_id : String?
}

///|
priv struct ScheduledExit {
  edge : Int32
  only : Bool
  window : WeekWindow
  active_during : Bool
  relation_id : String?
}

///|
priv struct TurnClock {
  minutes : (Int64, Int64)?
  states : Map[Int32, Array[(Bool, Bool)]]
  unavailable_reason : String
}

///|
fn floor_div(value : Int64, divisor : Int64) -> Int64 {
  let quotient = value / divisor
  if value % divisor < 0L {
    quotient - 1L
  } else {
    quotient
  }
}

///|
fn WeekWindow::valid(self : WeekWindow) -> Bool {
  !self.weekdays.is_empty() &&
  self.weekdays.iter().all(day => day >= 0 && day < 7) &&
  self.start_minute >= 0 &&
  self.start_minute < 1440 &&
  self.end_minute >= 0 &&
  self.end_minute <= 1440 &&
  self.end_minute != self.start_minute
}

///|
fn WeekWindow::includes(self : WeekWindow, minute : Int32) -> Bool {
  let day = minute / 1440
  let minute_of_day = minute % 1440
  if self.start_minute < self.end_minute {
    self.weekdays.contains(day) &&
    minute_of_day >= self.start_minute &&
    minute_of_day < self.end_minute
  } else {
    (self.weekdays.contains(day) && minute_of_day >= self.start_minute) ||
    (self.weekdays.contains((day + 6) % 7) && minute_of_day < self.end_minute)
  }
}

///|
fn ScheduledExit::evaluate(
  self : ScheduledExit,
  interval : (Int64, Int64)?,
) -> (Bool, Bool) {
  guard interval is Some((start, end)) && end - start < 10080L else {
    return (!self.active_during, true)
  }
  let first = (((start + 4320L) % 10080L + 10080L) % 10080L).to_int()
  let inside = self.window.includes(first)
  for delta in 1..<=(end - start).to_int() {
    if self.window.includes((first + delta) % 10080) != inside {
      return (!self.active_during, true)
    }
  }
  (inside == self.active_during, false)
}

///|
fn Network::scheduled_exit(
  self : Network,
  approach : Int32,
  departure : Int32,
  clock : TurnClock,
) -> (Bool, Bool) {
  guard self.scheduled.get(approach) is Some(rules) else {
    return (true, false)
  }
  let states = match clock.states.get(approach) {
    Some(values) => values
    None => {
      let values = rules.map(rule => rule.evaluate(clock.minutes))
      clock.states[approach] = values
      values
    }
  }
  let mut uncertain = false
  for i, rule in rules {
    let (active, unknown) = states[i]
    if active && (departure == rule.edge) != rule.only {
      return (false, unknown)
    }
    uncertain = uncertain || unknown
  }
  (true, uncertain)
}

///|
fn weekday_index(text : String) -> Int32? {
  match text {
    "Mo" => Some(0)
    "Tu" => Some(1)
    "We" => Some(2)
    "Th" => Some(3)
    "Fr" => Some(4)
    "Sa" => Some(5)
    "Su" => Some(6)
    _ => None
  }
}

///|
fn parse_clock(text : String) -> Int32? {
  guard text.length() == 5 &&
    text[2] == ':' &&
    [text[0], text[1], text[3], text[4]]
    .iter()
    .all(ch => ch >= '0' && ch <= '9') else {
    return None
  }
  let hour = (text[0].to_int() - 48) * 10 + text[1].to_int() - 48
  let minute = (text[3].to_int() - 48) * 10 + text[4].to_int() - 48
  if minute < 60 && hour * 60 + minute <= 1440 {
    Some(hour * 60 + minute)
  } else {
    None
  }
}

///|
fn parse_turn_condition(value : String) -> (String, WeekWindow)? {
  guard value.split("@").map(part => part.trim().to_owned()).to_array()
    is [kind, expression] else {
    return None
  }
  let expression = if expression.has_prefix("(") && expression.has_suffix(")") {
    expression[1:expression.length() - 1].trim().to_owned()
  } else {
    expression
  }
  let words = expression.split(" ").filter(part => !part.is_empty()).to_array()
  let (days, hours) = match words {
    [hours] => ("Mo-Su", hours.to_owned())
    [days, hours] => (days.to_owned(), hours.to_owned())
    _ => return None
  }
  let weekdays : Array[Int32] = []
  for item in days.split(",") {
    match item.split("-").map(part => part.to_owned()).to_array() {
      [day] => {
        guard weekday_index(day) is Some(index) else { return None }
        weekdays.push(index)
      }
      [first, last] => {
        guard weekday_index(first) is Some(a) && weekday_index(last) is Some(b) else {
          return None
        }
        for i in 0..<=((b - a + 7) % 7) {
          weekdays.push((a + i) % 7)
        }
      }
      _ => return None
    }
  }
  guard hours.split("-").map(part => part.to_owned()).to_array() is [start, end] &&
    parse_clock(start) is Some(start_minute) &&
    parse_clock(end) is Some(end_minute) else {
    return None
  }
  let window = { weekdays, start_minute, end_minute, }
  if window.valid() {
    Some((kind, window))
  } else {
    None
  }
}
