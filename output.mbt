///|
pub fn MatchReport::to_geojson(self : MatchReport) -> Json {
  let features : Array[Json] = []
  for leg in self.legs {
    let coordinates : Array[Json] = []
    let mut previous : Coordinate? = None
    for span in leg.roads {
      for point in span.shape {
        if previous != Some(point) {
          coordinates.push(ToJson::to_json([point.lon, point.lat]))
          previous = Some(point)
        }
      }
    }
    if coordinates.length() < 2 {
      continue
    }
    features.push({
      "type": "Feature",
      "geometry": {
        "type": "LineString",
        "coordinates": ToJson::to_json(coordinates),
      },
      "properties": {
        "first_point": ToJson::to_json(leg.first_point),
        "last_point": ToJson::to_json(leg.last_point),
        "uses_time": ToJson::to_json(leg.uses_time),
        "constraint_unverified": ToJson::to_json(leg.constraint_unverified),
        "constraint_notes": ToJson::to_json(leg.constraint_notes),
        "search_limited": ToJson::to_json(leg.search_limited),
        "inferred": true,
        "road_ids": ToJson::to_json(leg.roads.map(span => span.road_id)),
      },
    })
  }
  { "type": "FeatureCollection", "features": ToJson::to_json(features) }
}

///|
/// Export original and snapped positions with a shared zero-based observation ID.
pub fn MatchReport::observations_geojson(
  self : MatchReport,
  source_records~ : Array[Int32] = [],
) -> Json {
  let features : Array[Json] = []
  for i, point in self.points {
    fn add(kind : String, position : Coordinate) {
      features.push({
        "type": "Feature",
        "geometry": {
          "type": "Point",
          "coordinates": ToJson::to_json([position.lon, position.lat]),
        },
        "properties": {
          "observation_id": ToJson::to_json(i),
          "source_record": ToJson::to_json(
            source_records.get(i).unwrap_or(i + 1),
          ),
          "kind": ToJson::to_json(kind),
          "segment": ToJson::to_json(point.observation.segment),
          "status": ToJson::to_json(point.status),
          "reason": point.reason.map(ToJson::to_json).unwrap_or(Json::null()),
          "road_id": point.road_id.map(ToJson::to_json).unwrap_or(Json::null()),
          "distance_m": point.distance_m
          .map(ToJson::to_json)
          .unwrap_or(Json::null()),
          "time_ms": point.observation.time_ms
          .map(ToJson::to_json)
          .unwrap_or(Json::null()),
        },
      })
    }
    add("original", point.observation.point)
    if point.snapped is Some(position) {
      add("snapped", position)
    }
  }
  { "type": "FeatureCollection", "features": ToJson::to_json(features) }
}

///|
pub fn read_network(input : String) -> Network raise {
  let json = @json.parse(input)
  let data : NetworkData = @json.from_json(json)
  let timed_turns : Array[ScheduledTurn] = if json is Object(fields) &&
    fields.get("timed_turns") is Some(rules) {
    @json.from_json(rules)
  } else {
    []
  }
  let import_issues : Array[ImportIssue] = if json is Object(fields) &&
    fields.get("import_issues") is Some(issues) {
    @json.from_json(issues)
  } else {
    []
  }
  Network::build(data, timed_turns~, import_issues~)
}
