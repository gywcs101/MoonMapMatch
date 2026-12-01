///|
fn pt(lon : Double, lat : Double) -> @MoonMapMatch.Coordinate {
  { lon, lat, }
}

///|
fn sample(
  lon : Double,
  lat : Double,
  timestamp : Int64?,
  segment : Int32,
) -> @MoonMapMatch.Observation {
  { point: pt(lon, lat), time_ms: timestamp, segment, }
}

///|
fn small_network(
  turns : Array[@MoonMapMatch.TurnRule],
  timed_turns~ : Array[@MoonMapMatch.ScheduledTurn] = [],
) -> @MoonMapMatch.Network raise {
  let a = pt(0.0, 0.0)
  let b = pt(0.001, 0.0)
  let c = pt(0.002, 0.0)
  let d = pt(0.003, 0.0)
  let e = pt(0.002, 0.001)
  @MoonMapMatch.Network::build(
    {
      version: 1,
      nodes: [
        { id: "a", point: a, },
        { id: "b", point: b, },
        { id: "c", point: c, },
        { id: "d", point: d, },
        { id: "e", point: e, },
      ],
      edges: [
        { id: "a+", from: "a", to: "b", shape: [a, b], },
        { id: "b+", from: "b", to: "c", shape: [b, c], },
        { id: "c+", from: "c", to: "d", shape: [c, d], },
        { id: "spur", from: "c", to: "e", shape: [c, e], },
      ],
      turns,
      uncertain_edges: [],
    },
    timed_turns~,
  )
}

///|
test "a scheduled ban can close a normally available turn" {
  let graph = small_network([], timed_turns=[
    {
      rule: { kind: "no", edges: ["a+", "b+"], },
      window: { weekdays: [0], start_minute: 420, end_minute: 540, },
      active_during: true,
      static_rule_index: None,
      relation_id: None,
    },
  ])
  let options = { ..@MoonMapMatch.MatchOptions::default(), radius_m: 8.0, }
  let monday = [
    sample(0.0005, 0.0, Some(374400000L), 0),
    sample(0.0015, 0.0, Some(374410000L), 0),
  ]
  let closed = graph.match_track(monday, options~, utc_offset_minutes=0)
  assert_true(closed.legs.is_empty())
  assert_eq(closed.points[1].reason, Some("no_connection"))
  let outside = graph.match_track(monday, options~, utc_offset_minutes=180)
  assert_eq(outside.legs.length(), 1)
  assert_false(outside.legs[0].constraint_unverified)
  let no_offset = graph.match_track(monday, options~)
  assert_eq(no_offset.legs.length(), 1)
  assert_true(no_offset.legs[0].constraint_unverified)
}

///|
test "partial first and last roads and missing times" {
  let graph = small_network([])
  let opts = { ..@MoonMapMatch.MatchOptions::default(), radius_m: 8.0, }
  let result = graph.match_track(
    [
      sample(0.0005, 0.0, Some(0L), 0),
      sample(0.0015, 0.0, Some(10000L), 0),
      sample(0.0025, 0.0, None, 0),
    ],
    options=opts,
  )
  assert_eq(result.legs.length(), 2)
  assert_true(result.legs[0].uses_time)
  assert_false(result.legs[1].uses_time)
  assert_true((result.legs[0].distance_m - 111.195).abs() < 0.01)
  assert_eq(result.legs[0].roads.map(x => x.road_id), ["a+", "b+"])
}

///|
test "forbidden turn survives an observation in the middle of the via road" {
  let graph = small_network([{ kind: "no", edges: ["a+", "b+", "c+"], }])
  let opts = { ..@MoonMapMatch.MatchOptions::default(), radius_m: 8.0, }
  let report = graph.match_track(
    [
      sample(0.0005, 0.0, None, 0),
      sample(0.0015, 0.0, None, 0),
      sample(0.0025, 0.0, None, 0),
    ],
    options=opts,
  )
  assert_eq(report.legs.length(), 1)
  assert_eq(report.points[2].reason, Some("no_connection"))
}

///|
test "only turn forbids exiting the required continuation" {
  let graph = small_network([{ kind: "only", edges: ["a+", "b+", "c+"], }])
  let opts = { ..@MoonMapMatch.MatchOptions::default(), radius_m: 8.0, }
  let report = graph.match_track(
    [
      sample(0.0005, 0.0, None, 0),
      sample(0.0015, 0.0, None, 0),
      sample(0.002, 0.0005, None, 0),
    ],
    options=opts,
  )
  assert_eq(report.legs.length(), 1)
  assert_eq(report.points[2].reason, Some("no_connection"))
}

///|
test "reverse progress on a one-way road cannot be treated as a forward span" {
  let graph = small_network([])
  let opts = { ..@MoonMapMatch.MatchOptions::default(), radius_m: 8.0, }
  let report = graph.match_track(
    [sample(0.00075, 0.0, None, 0), sample(0.00025, 0.0, None, 0)],
    options=opts,
  )
  assert_true(report.legs.is_empty())
  assert_eq(report.points[1].reason, Some("no_connection"))
}

///|
test "a drifting sample does not switch to an unconnected parallel road" {
  let a = pt(0.0, 0.0)
  let b = pt(0.002, 0.0)
  let c = pt(0.0, 0.00018)
  let d = pt(0.002, 0.00018)
  let graph = @MoonMapMatch.Network::build({
    version: 1,
    nodes: [
      { id: "a", point: a, },
      { id: "b", point: b, },
      { id: "c", point: c, },
      { id: "d", point: d, },
    ],
    edges: [
      { id: "main", from: "a", to: "b", shape: [a, b], },
      { id: "parallel", from: "c", to: "d", shape: [c, d], },
    ],
    turns: [],
    uncertain_edges: [],
  })
  let samples = [
    sample(0.0002, 0.0, None, 0),
    sample(0.001, 0.00016, None, 0),
    sample(0.0018, 0.0, None, 0),
  ]
  let result = graph.match_track(samples)
  assert_eq(result.legs.length(), 2)
  assert_eq(result.points.map(p => p.road_id), [
    Some("main"),
    Some("main"),
    Some("main"),
  ])
  let nearest = { ..@MoonMapMatch.MatchOptions::default(), nearest_only: true, }
  let baseline = graph.match_track(samples, options=nearest)
  assert_eq(baseline.points[1].road_id, Some("parallel"))
  assert_true(baseline.legs.is_empty())
}

///|
test "a timed trip can follow a long detour between nearby observations" {
  let a = pt(0.0, 0.0)
  let b = pt(0.006, 0.0)
  let c = pt(0.006, 0.0012)
  let d = pt(0.0, 0.0012)
  let graph = @MoonMapMatch.Network::build({
    version: 1,
    nodes: [
      { id: "a", point: a, },
      { id: "b", point: b, },
      { id: "c", point: c, },
      { id: "d", point: d, },
    ],
    edges: [
      { id: "ab", from: "a", to: "b", shape: [a, b], },
      { id: "bc", from: "b", to: "c", shape: [b, c], },
      { id: "cd", from: "c", to: "d", shape: [c, d], },
    ],
    turns: [],
    uncertain_edges: [],
  })
  let observations = [
    sample(0.0002, 0.0, Some(0L), 0),
    sample(0.0002, 0.0012, Some(60000L), 0),
  ]
  let report = graph.match_track(observations)
  assert_eq(report.legs.length(), 1)
  assert_eq(report.legs[0].roads.map(road => road.road_id), ["ab", "bc", "cd"])
  assert_true(report.legs[0].distance_m > 1400.0)
  let smaller_limit = {
    ..@MoonMapMatch.MatchOptions::default(),
    transition_limit_m: 700.0,
  }
  let limited = graph.match_track(observations, options=smaller_limit)
  assert_true(limited.legs.is_empty())
}

///|
test "gaps, segment boundaries and stray samples remain visible" {
  let graph = small_network([])
  let opts = { ..@MoonMapMatch.MatchOptions::default(), radius_m: 8.0, }
  let report = graph.match_track(
    [
      sample(0.0001, 0.0, Some(0L), 0),
      sample(0.0002, 0.0, Some(150000L), 0),
      sample(0.0003, 0.0, None, 1),
      sample(0.0004, 0.03, None, 1),
      sample(0.0005, 0.0, None, 1),
    ],
    options=opts,
  )
  assert_true(report.legs.is_empty())
  assert_eq(report.points.map(p => p.reason), [
    None,
    Some("time_gap"),
    Some("segment_boundary"),
    Some("no_candidate"),
    Some("after_unmatched"),
  ])
}

///|
test "CSV accepts quoted fields, timezones, and missing times" {
  let track = @MoonMapMatch.read_csv(
    "longitude,latitude,time,segment\r\n\"1.2\",3,1970-01-01T08:00:00.125+08:00,\"甲,乙\"\r\n1.3,3,,丙",
  )
  assert_eq(track[0].time_ms, Some(125L))
  assert_eq(track[1].time_ms, None)
  assert_eq(track[1].segment, 1)
}

///|
test "CSV integer times default to milliseconds, with seconds opt-in" {
  let input = "longitude,latitude,time\n1.2,3,1764547200000\n1.3,3,1764547210000"
  let track = @MoonMapMatch.read_csv(input)
  assert_eq(track[0].time_ms, Some(1764547200000L))
  assert_eq(track[1].time_ms, Some(1764547210000L))
  let input = "lon,lat,timestamp\n1.2,3,1764547200\n1.3,3,1764547210"
  let track = @MoonMapMatch.read_csv_report(input, unix_time_unit=Seconds)
  assert_eq(track.observations[0].time_ms, Some(1764547200000L))
  assert_eq(track.observations[1].time_ms, Some(1764547210000L))
}

///|
test "program input reports an invalid sample and rejects invalid options" {
  let graph = small_network([])
  let samples = [sample(0.0005, 0.0, None, 0), sample(0.0006, 91.0, None, 0)]
  let error = Ok(graph.match_track(samples)) catch { e => Err(e) }
  assert_true(error is Err(@MoonMapMatch.InvalidObservation(1)))
  let zero = { ..@MoonMapMatch.MatchOptions::default(), sigma_m: 0.0, }
  assert_true(
    (Ok(graph.match_track([], options=zero)) catch { e => Err(e) })
    is Err(@MoonMapMatch.InvalidOptions),
  )
  let negative = { ..@MoonMapMatch.MatchOptions::default(), radius_m: -1.0, }
  assert_true(
    (Ok(graph.match_track([], options=negative)) catch { e => Err(e) })
    is Err(@MoonMapMatch.InvalidOptions),
  )
}

///|
test "empty and singleton observations have no invented route" {
  let graph = small_network([])
  let empty = graph.match_track([])
  assert_true(empty.points.is_empty() && empty.legs.is_empty())
  let isolated = graph.match_track([sample(0.0005, 0.0, None, 0)])
  assert_eq(isolated.points[0].road_id, Some("a+"))
  assert_true(isolated.legs.is_empty())
  let offroad = graph.match_track([sample(0.0005, 0.1, None, 0)])
  assert_eq(offroad.points[0].reason, Some("no_candidate"))
}

///|
test "GPX CSV and program observations match through the same network" {
  let graph = small_network([])
  let rows = @MoonMapMatch.read_csv(
    "longitude,latitude,time\n0.0005,0,0\n0.0015,0,10000",
  )
  let tracks = @MoonMapMatch.read_gpx(
    "<gpx version=\"1.1\" creator=\"test\"><trk><trkseg>" +
    "<trkpt lat=\"0\" lon=\"0.0005\"><time>1970-01-01T00:00:00Z</time></trkpt>" +
    "<trkpt lat=\"0\" lon=\"0.0015\"><time>1970-01-01T00:00:10Z</time></trkpt>" +
    "</trkseg></trk></gpx>",
  )
  let program = [
    sample(0.0005, 0.0, Some(0L), 0),
    sample(0.0015, 0.0, Some(10000L), 0),
  ]
  let expected = graph.match_track(program).to_geojson().stringify()
  assert_eq(graph.match_track(rows).to_geojson().stringify(), expected)
  assert_eq(graph.match_track(tracks).to_geojson().stringify(), expected)
}

///|
test "zero-length topology is traversable and bounded search is reported" {
  let a = pt(0.0, 0.0)
  let b = pt(0.001, 0.0)
  let c = pt(0.002, 0.0)
  let d = pt(0.0015, 0.00005)
  let e = pt(0.002, 0.00005)
  let data : @MoonMapMatch.NetworkData = {
    version: 1,
    nodes: [
      { id: "a", point: a, },
      { id: "b", point: b, },
      { id: "alias", point: b, },
      { id: "c", point: c, },
      { id: "d", point: d, },
      { id: "e", point: e, },
    ],
    edges: [
      { id: "ab", from: "a", to: "b", shape: [a, b], },
      { id: "connector", from: "b", to: "alias", shape: [b, b], },
      { id: "bc", from: "alias", to: "c", shape: [b, c], },
      { id: "de", from: "d", to: "e", shape: [d, e], },
    ],
    turns: [],
    uncertain_edges: [],
  }
  let broken = { ..data, nodes: data.nodes[1:].to_owned(), }
  assert_true(
    (Ok(@MoonMapMatch.Network::build(broken)) catch { e => Err(e) })
    is Err(@MoonMapMatch.InvalidNetwork(_)),
  )
  let graph = @MoonMapMatch.Network::build(data)
  let end_only = graph.match_track([sample(0.001, 0.0, None, 0)])
  assert_true(end_only.points[0].road_id != Some("connector"))
  let samples = [sample(0.0004, 0.0, None, 0), sample(0.0017, 0.0, None, 0)]
  let defaults = { ..@MoonMapMatch.MatchOptions::default(), radius_m: 8.0, }
  let result = graph.match_track(samples, options=defaults)
  assert_eq(result.legs[0].roads.map(road => road.road_id), [
    "ab", "connector", "bc",
  ])
  assert_eq(result.legs[0].roads[1].end_m, 0.0)
  assert_false(result.legs[0].search_limited)
  let partial = graph.match_track(samples, options={
    ..defaults,
    search_budget: 2,
  })
  assert_true(partial.legs[0].search_limited)
  let exhausted = graph.match_track(samples, options={
    ..defaults,
    search_budget: 1,
  })
  assert_eq(exhausted.points[1].reason, Some("search_limit"))
  let disconnected = graph.match_track(
    [samples[0], sample(0.0017, 0.00005, None, 0)],
    options={ ..defaults, radius_m: 2.0, },
  )
  assert_eq(disconnected.points[1].reason, Some("no_connection"))
}
