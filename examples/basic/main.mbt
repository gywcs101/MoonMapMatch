///|
fn main {
  try {
    let a : @matchlib.Coordinate = { lon: 0.0, lat: 0.0, }
    let b : @matchlib.Coordinate = { lon: 0.001, lat: 0.0, }
    let roads = @matchlib.Network::build({
      version: 1,
      nodes: [{ id: "west", point: a, }, { id: "east", point: b, }],
      edges: [{ id: "eastbound", from: "west", to: "east", shape: [a, b], }],
      turns: [],
      uncertain_edges: [],
    })
    let observations = @matchlib.read_csv(
      "longitude,latitude,time\n0.0001,0,2026-12-01T09:00:00Z\n0.0009,0,2026-12-01T09:00:10Z",
    )
    let result = roads.match_track(observations)
    println(result.to_geojson().stringify())
  } catch {
    error => abort(error.to_string())
  }
}
