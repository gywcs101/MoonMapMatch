///|
#derive(Debug, ToJson)
pub(all) struct ImportIssue {
  relation_id : String?
  reason : String
  affected_roads : Array[String]
}

///|
#derive(Debug, ToJson)
pub(all) struct OsmImport {
  network : NetworkData
  issues : Array[ImportIssue]
}

///|
priv struct OsmPart {
  id : String
  from : Int64
  to : Int64
}

///|
priv struct OsmIndex {
  parts : Map[Int64, Array[OsmPart]]
  outgoing : Map[Int64, Array[(Int64, OsmPart)]]
}

///|
fn tags_map(tags : Array[@osm.Tag]) -> Map[String, String] {
  let map : Map[String, String] = Map([])
  for tag in tags {
    map[tag.key] = tag.value
  }
  map
}

///|
fn first_tag(tags : Map[String, String], keys : Array[String]) -> String? {
  for key in keys {
    if tags.get(key) is Some(value) {
      return Some(value)
    }
  }
  None
}

///|
fn vehicle_road(tags : Map[String, String]) -> Bool {
  guard tags.get("highway") is Some(kind) else { return false }
  let allowed = match kind {
    "motorway"
    | "motorway_link"
    | "trunk"
    | "trunk_link"
    | "primary"
    | "primary_link"
    | "secondary"
    | "secondary_link"
    | "tertiary"
    | "tertiary_link"
    | "unclassified"
    | "residential"
    | "living_street"
    | "service"
    | "road"
    | "track" => true
    _ => false
  }
  if !allowed {
    return false
  }
  let access = first_tag(tags, [
    "motorcar", "motor_vehicle", "vehicle", "access",
  ])
  match access {
    Some("no" | "private" | "agricultural" | "forestry" | "emergency") => false
    _ => true
  }
}

///|
fn road_direction(tags : Map[String, String]) -> Int32 {
  match
    first_tag(tags, [
      "oneway:motorcar", "oneway:motor_vehicle", "oneway:vehicle", "oneway",
    ]) {
    Some("-1" | "reverse") => -1
    Some("yes" | "true" | "1") => 1
    Some(_) => 0
    None =>
      if tags.get("junction") == Some("roundabout") ||
        tags.get("highway") == Some("motorway") {
        1
      } else {
        0
      }
  }
}

///|
fn OsmIndex::register(self : OsmIndex, way : Int64, part : OsmPart) -> Unit {
  match self.parts.get(way) {
    Some(items) => items.push(part)
    None => self.parts[way] = [part]
  }
  match self.outgoing.get(part.from) {
    Some(items) => items.push((way, part))
    None => self.outgoing[part.from] = [(way, part)]
  }
}

///|
fn OsmIndex::follow_vias(
  self : OsmIndex,
  via : Array[Int64],
  to_way : Int64,
  node : Int64,
  index : Int32,
  consumed : Bool,
  path : Array[OsmPart],
  seen : Map[(Int32, Int64), Bool],
  complete : Array[Array[String]],
  fuel : Ref[Int32],
) -> Unit {
  if fuel.val == 0 || complete.length() > 1 || path.length() > 512 {
    return
  }
  fuel.val -= 1
  let edges = self.outgoing.get(node).unwrap_or([])
  if index == via.length() {
    for edge in edges {
      if edge.0 == to_way {
        let result = path.map(part => part.id)
        result.push(edge.1.id)
        complete.push(result)
      }
    }
    return
  }
  if consumed {
    self.follow_vias(
      via,
      to_way,
      node,
      index + 1,
      false,
      path,
      seen,
      complete,
      fuel,
    )
  }
  for edge in edges {
    if edge.0 != via[index] || seen.contains((index, edge.1.to)) {
      continue
    }
    seen[(index, edge.1.to)] = true
    path.push(edge.1)
    self.follow_vias(
      via,
      to_way,
      edge.1.to,
      index,
      true,
      path,
      seen,
      complete,
      fuel,
    )
    ignore(path.pop())
    seen.remove((index, edge.1.to))
    if complete.length() > 1 {
      return
    }
  }
}

///|
fn OsmIndex::resolve_turn(
  self : OsmIndex,
  from : Int64,
  to : Int64,
  via_node : Int64?,
  via_ways : Array[Int64],
  kind : String,
) -> Array[String]? {
  let complete : Array[Array[String]] = []
  let fuel = Ref(20000)
  for start in self.parts.get(from).unwrap_or([]) {
    if via_node is Some(node) {
      if start.to != node {
        continue
      }
      for next in self.outgoing.get(node).unwrap_or([]) {
        if next.0 != to {
          continue
        }
        if kind.has_suffix("u_turn") && from == to && next.1.to != start.from {
          continue
        }
        complete.push([start.id, next.1.id])
      }
    } else if self.outgoing.get(start.to) is Some(next) &&
      next.iter().any(item => item.0 == via_ways[0]) {
      let seen : Map[(Int32, Int64), Bool] = Map([((0, start.to), true)])
      self.follow_vias(
        via_ways,
        to,
        start.to,
        0,
        false,
        [start],
        seen,
        complete,
        fuel,
      )
    }
    if complete.length() > 1 || fuel.val == 0 {
      return None
    }
  }
  if complete.length() == 1 {
    Some(complete[0])
  } else {
    None
  }
}

///|
fn OsmIndex::decode_turn(
  self : OsmIndex,
  members : Array[@osm.RelationMember],
  kind : String,
) -> Array[TurnRule]? {
  let from : Array[Int64] = []
  let to : Array[Int64] = []
  let vias : Array[Int64] = []
  let mut via_node : Int64? = None
  for entry in members {
    match (entry.role, entry.kind) {
      ("from", @osm.WayMember) => from.push(entry.id)
      ("to", @osm.WayMember) => to.push(entry.id)
      ("via", @osm.WayMember) => vias.push(entry.id)
      ("via", @osm.NodeMember) => {
        if via_node is Some(_) {
          return None
        }
        via_node = Some(entry.id)
      }
      _ => return None
    }
  }
  if from.is_empty() ||
    to.is_empty() ||
    (from.length() > 1 && kind != "no_entry") ||
    (to.length() > 1 && kind != "no_exit") ||
    (via_node is Some(_)) == !vias.is_empty() {
    return None
  }
  let rules : Array[TurnRule] = []
  for incoming in from {
    for outgoing in to {
      guard self.resolve_turn(incoming, outgoing, via_node, vias, kind)
        is Some(edges) else {
        return None
      }
      rules.push({
        kind: if kind.has_prefix("only_") {
          "only"
        } else {
          "no"
        },
        edges,
      })
    }
  }
  Some(rules)
}

///|
pub fn prepare_osm(input : Bytes) -> OsmImport raise InputError {
  let document = match @osm.decode_file(input, @osm.Limits::default()) {
    Ok(value) => value
    Err(error) => raise InvalidInput("PBF decode: " + error.message())
  }
  let coordinates : Map[Int64, Coordinate] = Map([])
  let used : Map[Int64, Bool] = Map([])
  for entity in document.entities {
    if entity is @osm.Node(id~, coordinate~, ..) {
      coordinates[id] = {
        lon: coordinate.longitude(),
        lat: coordinate.latitude(),
      }
    }
  }
  let index : OsmIndex = { parts: Map([]), outgoing: Map([]), }
  let nodes : Array[RoadNode] = []
  let edges : Array[RoadEdge] = []
  let issues : Array[ImportIssue] = []
  let uncertain : Map[String, Bool] = Map([])
  for entity in document.entities {
    guard entity is @osm.Way(id~, refs~, tags~) else { continue }
    let tags = tags_map(tags)
    if !vehicle_road(tags) {
      continue
    }
    let direction = road_direction(tags)
    let road_conditional = tags
      .keys()
      .any(key => {
        key.has_suffix(":conditional") &&
        (
          key.has_prefix("oneway") ||
          key.has_prefix("access") ||
          key.has_prefix("motor") ||
          key.has_prefix("vehicle")
        )
      })
    let affected : Array[String] = []
    for i in 1..<refs.length() {
      let a = refs[i - 1]
      let b = refs[i]
      if a == b {
        continue
      }
      guard coordinates.get(a) is Some(pa) && coordinates.get(b) is Some(pb) else {
        issues.push({
          relation_id: None,
          reason: "missing node on OSM way \{id} segment \{i}",
          affected_roads: [],
        })
        continue
      }
      if !used.contains(a) {
        nodes.push({ id: a.to_string(), point: pa, })
        used[a] = true
      }
      if !used.contains(b) {
        nodes.push({ id: b.to_string(), point: pb, })
        used[b] = true
      }
      fn add(
        from : Int64,
        to : Int64,
        first : Coordinate,
        last : Coordinate,
        suffix : String,
      ) {
        let road_id = "\{id}/\{i}\{suffix}"
        index.register(id, { id: road_id, from, to, })
        edges.push({
          id: road_id,
          from: from.to_string(),
          to: to.to_string(),
          shape: [first, last],
        })
        if road_conditional {
          uncertain[road_id] = true
          affected.push(road_id)
        }
      }
      if direction >= 0 {
        add(a, b, pa, pb, "+")
      }
      if direction <= 0 {
        add(b, a, pb, pa, "-")
      }
    }
    if !affected.is_empty() {
      issues.push({
        relation_id: None,
        reason: "conditional access or direction on OSM way \{id}",
        affected_roads: affected,
      })
    }
  }
  let turns : Array[TurnRule] = []
  for entity in document.entities {
    guard entity is @osm.Relation(id~, members~, tags~) else { continue }
    let tags = tags_map(tags)
    let relation_type = tags.get("type").unwrap_or("")
    if relation_type != "restriction" &&
      relation_type != "restriction:motorcar" &&
      relation_type != "restriction:motor_vehicle" {
      continue
    }
    let except = tags.get("except").unwrap_or("")
    if except
      .split(";")
      .any(value => {
        let mode = value.trim()
        mode == "motorcar" || mode == "motor_vehicle" || mode == "vehicle"
      }) {
      continue
    }
    let kind = first_tag(tags, [
      "restriction:motorcar", "restriction:motor_vehicle", "restriction:vehicle",
      "restriction",
    ]).unwrap_or("")
    let conditional = [
        "restriction:conditional", "restriction:motorcar:conditional", "restriction:motor_vehicle:conditional",
        "restriction:vehicle:conditional",
      ]
      .iter()
      .any(k => tags.contains(k))
    if kind == "" &&
      !conditional &&
      tags.keys().any(k => k.has_prefix("restriction:")) {
      continue
    }
    let mut issue = if conditional {
      "conditional turn restriction"
    } else {
      "unresolved static turn restriction"
    }
    if kind.has_prefix("no_") || kind.has_prefix("only_") {
      match index.decode_turn(members, kind) {
        Some(values) if !conditional => {
          turns.append(values)
          continue
        }
        Some(_) => ()
        None =>
          issue = if conditional {
            "conditional and unresolved turn restriction"
          } else {
            issue
          }
      }
    }
    let affected : Array[String] = []
    let visited : Map[String, Bool] = Map([])
    for entry in members {
      if entry.kind is @osm.WayMember {
        for part in index.parts.get(entry.id).unwrap_or([]) {
          if !visited.contains(part.id) {
            visited[part.id] = true
            uncertain[part.id] = true
            affected.push(part.id)
          }
        }
      }
    }
    issues.push({
      relation_id: Some(id.to_string()),
      reason: issue,
      affected_roads: affected,
    })
  }
  let network = {
    version: 1,
    nodes,
    edges,
    turns,
    uncertain_edges: uncertain.keys().to_array(),
  }
  { network, issues, }
}
