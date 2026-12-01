///|
#derive(Debug, FromJson, ToJson)
pub(all) struct Observation {
  point : Coordinate
  time_ms : Int64?
  segment : Int32
}

///|
#derive(Debug, ToJson)
pub(all) struct PointResult {
  observation : Observation
  road_id : String?
  snapped : Coordinate?
  distance_m : Double?
  status : String
  reason : String?
}

///|
#derive(Debug, ToJson)
pub(all) struct Traversal {
  road_id : String
  start_m : Double
  end_m : Double
  shape : Array[Coordinate]
  constraint_unverified : Bool
}

///|
#derive(Debug, Eq, ToJson)
pub(all) struct ConstraintNote {
  code : String
  road_id : String
  relation_id : String?
  detail : String?
}

///|
#derive(Debug, ToJson)
pub(all) struct MatchLeg {
  first_point : Int32
  last_point : Int32
  uses_time : Bool
  roads : Array[Traversal]
  distance_m : Double
  constraint_unverified : Bool
  constraint_notes : Array[ConstraintNote]
  search_limited : Bool
}

///|
#derive(Debug, ToJson)
pub(all) struct MatchReport {
  version : Int32
  points : Array[PointResult]
  legs : Array[MatchLeg]
}

///|
pub(all) struct MatchOptions {
  radius_m : Double
  candidates : Int32
  sigma_m : Double
  beta_m : Double
  gap_ms : Int64
  speed_mps : Double
  transition_limit_m : Double
  search_budget : Int32
  nearest_only : Bool
}

///|
pub fn MatchOptions::default() -> MatchOptions {
  {
    radius_m: 100.0,
    candidates: 8,
    sigma_m: 10.0,
    beta_m: 30.0,
    gap_ms: 120000L,
    speed_mps: 55.0,
    transition_limit_m: 8000.0,
    search_budget: 4000,
    nearest_only: false,
  }
}

///|
#derive(Debug)
pub suberror MatchError {
  InvalidOptions
  InvalidObservation(Int32)
}

///|
priv struct Hypothesis {
  candidate : Candidate
  turns : TurnState
  score : Double
  parent : Int32
  point_index : Int32
  connection : Connection?
  status : String?
  uses_time : Bool
  clock : TurnClock?
  search_limited : Bool
}

///|
fn Network::span_output(self : Network, span : RoadSpan) -> Traversal {
  let edge = self.edges[span.edge]
  let shape : Array[Coordinate] = [self.unproject(edge.at(span.start))]
  for i in 1..<(edge.shape.length() - 1) {
    if edge.offsets[i] > span.start && edge.offsets[i] < span.end {
      shape.push(self.unproject(edge.shape[i]))
    }
  }
  shape.push(self.unproject(edge.at(span.end)))
  {
    road_id: edge.id,
    start_m: span.start,
    end_m: span.end,
    shape,
    constraint_unverified: edge.uncertain,
  }
}

///|
fn Edge::at(self : Edge, offset : Double) -> XY {
  for i in 1..<self.shape.length() {
    if self.offsets[i] >= offset && self.offsets[i] > self.offsets[i - 1] {
      let a = self.shape[i - 1]
      let b = self.shape[i]
      let t = (offset - self.offsets[i - 1]) /
        (self.offsets[i] - self.offsets[i - 1])
      return { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, }
    }
  }
  self.shape[self.shape.length() - 1]
}

///|
fn Network::connection_notes(
  self : Network,
  connection : Connection,
  clock : TurnClock?,
) -> Array[ConstraintNote] {
  let notes : Array[ConstraintNote] = []
  let seen : Map[Int32, Bool] = Map([])
  let timed_seen : Map[Int32, Bool] = Map([])
  for i, span in connection.spans {
    let road = self.edges[span.edge]
    if road.uncertain && !seen.contains(span.edge) {
      seen[span.edge] = true
      match self.road_issues.get(road.id) {
        Some(issues) =>
          for issue in issues {
            notes.push({
              code: "osm_import_constraint",
              road_id: road.id,
              relation_id: issue.relation_id,
              detail: Some(issue.reason),
            })
          }
        None =>
          notes.push({
            code: "unverified_road",
            road_id: road.id,
            relation_id: None,
            detail: None,
          })
      }
    }
    if connection.time_uncertain &&
      i + 1 < connection.spans.length() &&
      !timed_seen.contains(span.edge) &&
      clock is Some(context) &&
      self.scheduled.get(span.edge) is Some(exits) {
      timed_seen[span.edge] = true
      for rule in exits {
        if rule.evaluate(context.minutes).1 {
          let note = {
            code: if context.minutes is None {
              context.unavailable_reason
            } else {
              "schedule_boundary"
            },
            road_id: road.id,
            relation_id: rule.relation_id,
            detail: None,
          }
          if !notes.contains(note) {
            notes.push(note)
          }
        }
      }
    }
  }
  notes
}

///|
fn Network::finish_segment(
  self : Network,
  all : Array[Hypothesis],
  active : Array[Int32],
  points : Array[PointResult],
  legs : Array[MatchLeg],
) -> Unit {
  if active.is_empty() {
    return
  }
  let mut best = active[0]
  for index in active {
    if all[index].score > all[best].score {
      best = index
    }
  }
  let path : Array[Int32] = []
  while best >= 0 {
    path.push(best)
    best = all[best].parent
  }
  let ordered = path.rev()
  for step, index in ordered {
    let item = all[index]
    let point = points[item.point_index]
    let road = self.edges[item.candidate.edge]
    let mut uncertain = road.uncertain
    if item.connection is Some(connection) {
      uncertain = uncertain || connection.time_uncertain
      let roads = connection.spans.map(span => self.span_output(span))
      for part in roads {
        uncertain = uncertain || part.constraint_unverified
      }
      legs.push({
        first_point: all[item.parent].point_index,
        last_point: item.point_index,
        uses_time: item.uses_time,
        roads,
        distance_m: connection.length,
        constraint_unverified: uncertain,
        constraint_notes: if uncertain {
          self.connection_notes(connection, item.clock)
        } else {
          []
        },
        search_limited: item.search_limited,
      })
    } else if step + 1 == ordered.length() &&
      self.scheduled.contains(item.candidate.edge) {
      uncertain = true
    }
    points[item.point_index] = {
      observation: point.observation,
      road_id: Some(road.id),
      snapped: Some(self.unproject(item.candidate.point)),
      distance_m: Some(item.candidate.error_m),
      status: if uncertain {
        "constraint_unverified"
      } else {
        "matched"
      },
      reason: item.status,
    }
  }
  all.clear()
  active.clear()
}

///|
pub fn Network::match_track(
  self : Network,
  observations : Array[Observation],
  options~ : MatchOptions = MatchOptions::default(),
  utc_offset_minutes? : Int32,
) -> MatchReport raise MatchError {
  guard (
      utc_offset_minutes is None ||
      (utc_offset_minutes is Some(offset) && offset >= -840 && offset <= 840)
    ) &&
    options.radius_m > 0.0 &&
    options.radius_m <= 2000.0 &&
    options.candidates > 0 &&
    options.candidates <= 64 &&
    options.sigma_m >= 0.001 &&
    options.sigma_m <= 100000.0 &&
    options.beta_m >= 0.001 &&
    options.beta_m <= 100000.0 &&
    options.speed_mps > 0.0 &&
    options.speed_mps <= 200.0 &&
    options.gap_ms > 0L &&
    options.transition_limit_m > 0.0 &&
    options.transition_limit_m <= 100000.0 &&
    options.search_budget > 0 else {
    raise InvalidOptions
  }
  let points : Array[PointResult] = []
  let legs : Array[MatchLeg] = []
  let all : Array[Hypothesis] = []
  let active : Array[Int32] = []
  for index, sample in observations {
    guard sample.point.valid() else { raise InvalidObservation(index) }
    let here = project(sample.point, self.origin, self.lon_scale)
    let candidates = self.candidates(
      here,
      options.radius_m,
      if options.nearest_only {
        1
      } else {
        options.candidates
      },
    )
    let mut break_reason : String? = None
    let mut duration : Double? = None
    let mut local_interval : (Int64, Int64)? = None
    let mut direct = 0.0
    if index > 0 {
      let prev = observations[index - 1]
      direct = distance(here, project(prev.point, self.origin, self.lon_scale))
      if prev.segment != sample.segment {
        break_reason = Some("segment_boundary")
      } else if (prev.time_ms, sample.time_ms) is (Some(a), Some(b)) {
        let delta = b.to_double() - a.to_double()
        if delta < 0.0 {
          break_reason = Some("time_order")
        } else if delta > options.gap_ms.to_double() {
          break_reason = Some("time_gap")
        } else if delta > 0.0 || direct <= 0.001 {
          duration = Some(delta / 1000.0)
          if utc_offset_minutes is Some(offset) && !self.scheduled.is_empty() {
            local_interval = Some(
              (
                floor_div(a, 60000L) + offset.to_int64(),
                floor_div(b, 60000L) + offset.to_int64(),
              ),
            )
          }
        }
      }
    }
    points.push({
      observation: sample,
      road_id: None,
      snapped: None,
      distance_m: None,
      status: "unmatched",
      reason: if candidates.is_empty() {
        Some("no_candidate")
      } else {
        None
      },
    })
    if break_reason is Some(_) || candidates.is_empty() {
      self.finish_segment(all, active, points, legs)
    }
    if candidates.is_empty() {
      continue
    }
    let next : Map[(Int32, String), Hypothesis] = Map([])
    let mut limited = false
    if !active.is_empty() {
      let unavailable_reason = if (
          observations[index - 1].time_ms,
          sample.time_ms,
        )
        is (Some(_), Some(_)) {
        if duration is None {
          "ambiguous_time"
        } else {
          "missing_utc_offset"
        }
      } else {
        "missing_time"
      }
      let clock = {
        minutes: local_interval,
        states: Map([]),
        unavailable_reason,
      }
      let max_length = match duration {
        Some(seconds) =>
          (seconds * options.speed_mps + options.radius_m * 2.0).min(
            options.transition_limit_m,
          )
        None => options.transition_limit_m
      }
      // Use the same feasible path search for the full model and nearest-road baseline.
      for prev_index in active {
        let prev = all[prev_index]
        let (paths, exhausted) = self.connections(
          prev.candidate,
          prev.turns,
          candidates,
          max_length,
          options.search_budget,
          clock,
        )
        limited = limited || exhausted
        for i, entries in paths {
          let candidate = candidates[i]
          let error = candidate.error_m / options.sigma_m
          for _, connection in entries {
            let score = prev.score -
              error * error / 2.0 -
              (connection.length - direct).abs() / options.beta_m
            let key = (i, connection.turns.key)
            if next.get(key) is Some(old) && old.score >= score {
              continue
            }
            next[key] = {
              candidate,
              turns: connection.turns,
              score,
              parent: prev_index,
              point_index: index,
              connection: Some(connection),
              status: None,
              uses_time: duration is Some(_),
              clock: if connection.time_uncertain {
                Some(clock)
              } else {
                None
              },
              search_limited: false,
            }
          }
        }
      }
      if next.is_empty() {
        self.finish_segment(all, active, points, legs)
        break_reason = Some(
          if limited {
            "search_limit"
          } else {
            "no_connection"
          },
        )
      }
    } else if index > 0 && break_reason is None {
      break_reason = Some("after_unmatched")
    }
    active.clear()
    if next.is_empty() {
      for candidate in candidates {
        let error = candidate.error_m / options.sigma_m
        active.push(all.length())
        all.push({
          candidate,
          turns: self.initial_turn(candidate.edge),
          score: -error * error / 2.0,
          parent: -1,
          point_index: index,
          connection: None,
          status: break_reason,
          uses_time: false,
          clock: None,
          search_limited: false,
        })
      }
    } else {
      for item in next.values() {
        active.push(all.length())
        all.push({ ..item, search_limited: limited, })
      }
    }
  }
  self.finish_segment(all, active, points, legs)
  { version: 1, points, legs, }
}
