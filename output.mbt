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
        "inferred": true,
        "road_ids": ToJson::to_json(leg.roads.map(span => span.road_id)),
      },
    })
  }
  { "type": "FeatureCollection", "features": ToJson::to_json(features) }
}

///|
pub fn read_network(input : String) -> Network raise {
  let data : NetworkData = @json.from_json(@json.parse(input))
  Network::build(data)
}
