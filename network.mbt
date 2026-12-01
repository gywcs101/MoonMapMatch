///|
#derive(Debug, Eq, FromJson, ToJson)
pub(all) struct Coordinate {
  lon : Double
  lat : Double
}

///|
#derive(Debug, FromJson, ToJson)
pub(all) struct RoadNode {
  id : String
  point : Coordinate
}

///|
#derive(Debug, FromJson, ToJson)
pub(all) struct RoadEdge {
  id : String
  from : String
  to : String
  shape : Array[Coordinate]
}

///|
#derive(Debug, FromJson, ToJson)
pub(all) struct TurnRule {
  kind : String
  edges : Array[String]
}

///|
#derive(Debug, FromJson, ToJson)
pub(all) struct NetworkData {
  version : Int32
  nodes : Array[RoadNode]
  edges : Array[RoadEdge]
  turns : Array[TurnRule]
  uncertain_edges : Array[String]
}

///|
#derive(Debug)
pub suberror NetworkError {
  InvalidNetwork(String)
}

///|
priv struct XY {
  x : Double
  y : Double
}

///|
priv struct Edge {
  id : String
  from : Int32
  to : Int32
  shape : Array[XY]
  offsets : Array[Double]
  length : Double
  uncertain : Bool
}

///|
priv struct Rule {
  only : Bool
  edges : Array[Int32]
}

///|
pub struct Network {
  priv origin : Coordinate
  priv lon_scale : Double
  priv edges : Array[Edge]
  priv outgoing : Array[Array[Int32]]
  priv cells : Map[(Int32, Int32), Array[(Int32, Int32)]]
  priv long_segments : Array[(Int32, Int32)]
  priv rules : Array[Rule]
  priv rule_starts : Map[Int32, Array[Int32]]
  priv rule_interiors : Array[Bool]
  priv scheduled : Map[Int32, Array[ScheduledExit]]
  priv road_issues : Map[String, Array[ImportIssue]]
}

///|
let lat_scale : Double = 111195.0802335329

///|
let cell_size : Double = 100.0

///|
fn Coordinate::valid(self : Coordinate) -> Bool {
  self.lon >= -180.0 &&
  self.lon <= 180.0 &&
  self.lat >= -90.0 &&
  self.lat <= 90.0
}

///|
fn project(point : Coordinate, origin : Coordinate, scale : Double) -> XY {
  {
    x: (point.lon - origin.lon) * scale,
    y: (point.lat - origin.lat) * lat_scale,
  }
}

///|
fn Network::unproject(self : Network, point : XY) -> Coordinate {
  {
    lon: self.origin.lon + point.x / self.lon_scale,
    lat: self.origin.lat + point.y / lat_scale,
  }
}

///|
fn distance(a : XY, b : XY) -> Double {
  let dx = a.x - b.x
  let dy = a.y - b.y
  (dx * dx + dy * dy).sqrt()
}

///|
fn cell(value : Double) -> Int32 {
  (value / cell_size).floor().to_int()
}

///|
pub fn Network::build(
  data : NetworkData,
  timed_turns~ : Array[ScheduledTurn] = [],
  import_issues~ : Array[ImportIssue] = [],
) -> Network raise NetworkError {
  guard data.version == 1 else {
    raise InvalidNetwork("unsupported network version")
  }
  guard data.nodes.length() > 0 && data.edges.length() > 0 else {
    raise InvalidNetwork("network needs nodes and roads")
  }
  let origin = data.nodes[0].point
  let lon_scale = lat_scale * @math.cos(origin.lat * 0.017453292519943295)
  guard lon_scale > 100.0 else { raise InvalidNetwork("polar network") }
  let ids : Map[String, Int32] = Map([])
  for i, node in data.nodes {
    guard node.point.valid() && node.id != "" && !ids.contains(node.id) else {
      raise InvalidNetwork("invalid or duplicate node " + node.id)
    }
    guard (node.point.lon - origin.lon).abs() <= 10.0 &&
      (node.point.lat - origin.lat).abs() <= 3.0 else {
      raise InvalidNetwork("expected a regional network near node " + node.id)
    }
    ids[node.id] = i
  }
  let edge_ids : Map[String, Int32] = Map([])
  let uncertain : Map[String, Bool] = Map([])
  for id in data.uncertain_edges {
    uncertain[id] = true
  }
  let edges : Array[Edge] = []
  let outgoing : Array[Array[Int32]] = Array::makei(data.nodes.length(), _ => [])
  let cells : Map[(Int32, Int32), Array[(Int32, Int32)]] = Map([])
  let long_segments : Array[(Int32, Int32)] = []
  for i, road in data.edges {
    guard road.id != "" && !edge_ids.contains(road.id) else {
      raise InvalidNetwork("invalid or duplicate road " + road.id)
    }
    guard ids.get(road.from) is Some(from) && ids.get(road.to) is Some(to) else {
      raise InvalidNetwork("missing node on road " + road.id)
    }
    guard road.shape.length() >= 2 &&
      road.shape[0] == data.nodes[from].point &&
      road.shape[road.shape.length() - 1] == data.nodes[to].point else {
      raise InvalidNetwork("shape endpoints disagree on road " + road.id)
    }
    let shape : Array[XY] = []
    let offsets = [0.0]
    let mut length = 0.0
    for j, point in road.shape {
      guard point.valid() &&
        (point.lon - origin.lon).abs() <= 10.0 &&
        (point.lat - origin.lat).abs() <= 3.0 else {
        raise InvalidNetwork("invalid shape coordinate on road " + road.id)
      }
      let xy = project(point, origin, lon_scale)
      if j > 0 {
        let prev = shape[j - 1]
        length += distance(prev, xy)
        offsets.push(length)
        let x1 = cell(prev.x.min(xy.x))
        let x2 = cell(prev.x.max(xy.x))
        let y1 = cell(prev.y.min(xy.y))
        let y2 = cell(prev.y.max(xy.y))
        if (x2 - x1 + 1).to_int64() * (y2 - y1 + 1).to_int64() > 64L {
          long_segments.push((i, j - 1))
        } else {
          for x in x1..<(x2 + 1) {
            for y in y1..<(y2 + 1) {
              let key = (x, y)
              match cells.get(key) {
                Some(items) => items.push((i, j - 1))
                None => cells[key] = [(i, j - 1)]
              }
            }
          }
        }
      }
      shape.push(xy)
    }
    // Zero-length connectors can preserve distinct topological nodes in real road networks.
    edges.push({
      id: road.id,
      from,
      to,
      shape,
      offsets,
      length,
      uncertain: uncertain.contains(road.id),
    })
    edge_ids[road.id] = i
    outgoing[from].push(i)
  }
  for id in data.uncertain_edges {
    guard edge_ids.contains(id) else {
      raise InvalidNetwork("unknown uncertain road " + id)
    }
  }
  let rules : Array[Rule] = []
  let rule_starts : Map[Int32, Array[Int32]] = Map([])
  let rule_interiors = Array::make(edges.length(), false)
  let replaced : Map[Int32, Bool] = Map([])
  for timed in timed_turns {
    if timed.static_rule_index is Some(index) {
      guard !timed.active_during &&
        !replaced.contains(index) &&
        data.turns.get(index) is Some(base) &&
        base.kind == timed.rule.kind &&
        base.edges == timed.rule.edges else {
        raise InvalidNetwork("invalid fallback for scheduled turn")
      }
      replaced[index] = true
    }
  }
  for source_index, rule in data.turns {
    if replaced.contains(source_index) {
      continue
    }
    guard (rule.kind == "no" || rule.kind == "only") && rule.edges.length() >= 2 else {
      raise InvalidNetwork("invalid turn rule")
    }
    let path : Array[Int32] = []
    for id in rule.edges {
      guard edge_ids.get(id) is Some(edge) else {
        raise InvalidNetwork("unknown road in turn: " + id)
      }
      if path.last() is Some(prev) {
        guard edges[prev].to == edges[edge].from else {
          raise InvalidNetwork("disconnected turn at road " + id)
        }
      }
      path.push(edge)
    }
    let index = rules.length()
    for i in 1..<(path.length() - 1) {
      rule_interiors[path[i]] = true
    }
    rules.push({ only: rule.kind == "only", edges: path, })
    match rule_starts.get(path[0]) {
      Some(items) => items.push(index)
      None => rule_starts[path[0]] = [index]
    }
  }
  let scheduled : Map[Int32, Array[ScheduledExit]] = Map([])
  for timed in timed_turns {
    let rule = timed.rule
    guard timed.window.valid() &&
      (rule.kind == "no" || rule.kind == "only") &&
      rule.edges is [a, b] &&
      edge_ids.get(a) is Some(from) &&
      edge_ids.get(b) is Some(to) &&
      edges[from].to == edges[to].from else {
      raise InvalidNetwork("invalid scheduled node turn")
    }
    let exit = {
      edge: to,
      only: rule.kind == "only",
      window: timed.window,
      active_during: timed.active_during,
      relation_id: timed.relation_id,
    }
    match scheduled.get(from) {
      Some(exits) => exits.push(exit)
      None => scheduled[from] = [exit]
    }
  }
  let road_issues : Map[String, Array[ImportIssue]] = Map([])
  for issue in import_issues {
    for id in issue.affected_roads {
      guard edge_ids.contains(id) else {
        raise InvalidNetwork("unknown road in import issue: " + id)
      }
      match road_issues.get(id) {
        Some(issues) => issues.push(issue)
        None => road_issues[id] = [issue]
      }
    }
  }
  {
    origin,
    lon_scale,
    edges,
    outgoing,
    cells,
    long_segments,
    rules,
    rule_starts,
    rule_interiors,
    scheduled,
    road_issues,
  }
}

///|
pub fn Network::road_count(self : Network) -> Int32 {
  self.edges.length()
}
