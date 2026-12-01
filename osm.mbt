///|
#derive(Debug, FromJson, ToJson)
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
  timed_turns : Array[ScheduledTurn]
}

///|
pub fn OsmImport::network_json(self : OsmImport) -> Json {
  let json = ToJson::to_json(self.network)
  if json is Object(fields) {
    if !self.timed_turns.is_empty() {
      fields["timed_turns"] = ToJson::to_json(self.timed_turns)
    }
    if !self.issues.is_empty() {
      fields["import_issues"] = ToJson::to_json(self.issues)
    }
  }
  json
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
fn vehicle_road(tags : Map[String, String]) -> Bool {
  guard tags.get("highway") is Some(kind) else { return false }
  match kind {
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
}

///|
fn vehicle_access(
  tags : Map[String, String],
  direction : String,
) -> (String?, Bool) {
  let mut unknown = false
  for key in ["motorcar", "motor_vehicle", "vehicle", "access"] {
    let keys = if direction == "" {
      [key]
    } else {
      [key + ":" + direction, key]
    }
    for k in keys {
      if tags.get(k) is Some(value) {
        match value {
          "yes"
          | "designated"
          | "permissive"
          | "discouraged"
          | "no"
          | "private"
          | "agricultural"
          | "forestry"
          | "emergency"
          | "destination"
          | "customers"
          | "delivery"
          | "permit" => return (Some(value), unknown)
          _ => unknown = true
        }
      }
    }
  }
  (None, unknown)
}

///|
fn access_denied(access : String?) -> Bool {
  access is Some("no" | "private" | "agricultural" | "forestry" | "emergency")
}

///|
fn conditional_access(tags : Map[String, String]) -> Bool {
  tags
  .keys()
  .any(key => {
    if !key.has_suffix(":conditional") {
      return false
    }
    match key.split(":").next() {
      Some("access" | "vehicle" | "motor_vehicle" | "motorcar") => true
      Some("oneway") =>
        !key.has_prefix("oneway:bicycle:") && !key.has_prefix("oneway:foot:")
      _ => false
    }
  })
}

///|
fn road_direction(tags : Map[String, String]) -> (Int32, Bool) {
  let mut unknown = false
  for
    key in [
      "oneway:motorcar", "oneway:motor_vehicle", "oneway:vehicle", "oneway",
    ] {
    match tags.get(key) {
      Some("-1" | "reverse") => return (-1, unknown)
      Some("yes" | "true" | "1") => return (1, unknown)
      Some("no" | "false" | "0") => return (0, unknown)
      Some(_) => unknown = true
      None => ()
    }
  }
  let direction = if tags.get("junction") == Some("roundabout") ||
    tags.get("highway") == Some("motorway") {
    1
  } else {
    0
  }
  (direction, unknown)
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
/// Import a regional PBF. The entity limit covers nodes, ways and relations.
pub fn prepare_osm(
  input : Bytes,
  max_entities~ : Int32 = 2_000_000,
) -> OsmImport raise InputError {
  guard max_entities > 0 else {
    raise InvalidInput("max_entities must be positive")
  }
  let limits = { ..@osm.Limits::default(), max_entities, }
  let document = match @osm.decode_file(input, limits) {
    Ok(value) => value
    Err(error) => raise InvalidInput("PBF decode: " + error.message())
  }
  let coordinates : Map[Int64, Coordinate] = Map([])
  let blocked_nodes : Map[Int64, Bool] = Map([])
  let uncertain_nodes : Map[Int64, Bool] = Map([])
  let used : Map[Int64, Bool] = Map([])
  for entity in document.entities {
    if entity is @osm.Node(id~, coordinate~, tags~) {
      coordinates[id] = {
        lon: coordinate.longitude(),
        lat: coordinate.latitude(),
      }
      if !tags.is_empty() {
        let tags = tags_map(tags)
        let barrier = tags.get("barrier")
        let (access, unknown_access) = vehicle_access(tags, "")
        if access_denied(access) ||
          (
            access is None &&
            barrier
            is Some(
              "bollard"
              | "block"
              | "bus_trap"
              | "jersey_barrier"
              | "cycle_barrier",
            )
          ) {
          blocked_nodes[id] = true
        }
        if unknown_access ||
          conditional_access(tags) ||
          (
            access is None &&
            barrier is Some("gate" | "lift_gate" | "swing_gate" | "chain")
          ) {
          uncertain_nodes[id] = true
        }
      }
    }
  }
  let index : OsmIndex = { parts: Map([]), outgoing: Map([]), }
  let nodes : Array[RoadNode] = []
  let edges : Array[RoadEdge] = []
  let issues : Array[ImportIssue] = []
  let uncertain : Map[String, Bool] = Map([])
  let barrier_incoming : Map[Int64, Array[OsmPart]] = Map([])
  let node_affected : Map[Int64, Array[String]] = Map([])
  for entity in document.entities {
    guard entity is @osm.Way(id~, refs~, tags~) else { continue }
    let tags = tags_map(tags)
    if !vehicle_road(tags) {
      continue
    }
    let (direction, unknown_direction) = road_direction(tags)
    let way_conditional = conditional_access(tags)
    let (forward, forward_unknown) = vehicle_access(tags, "forward")
    let (backward, backward_unknown) = vehicle_access(tags, "backward")
    let direction_affected : Array[String] = []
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
        let part = { id: road_id, from, to, }
        index.register(id, part)
        if blocked_nodes.contains(to) {
          match barrier_incoming.get(to) {
            Some(parts) => parts.push(part)
            None => barrier_incoming[to] = [part]
          }
        }
        for endpoint in [from, to] {
          if uncertain_nodes.contains(endpoint) {
            uncertain[road_id] = true
            match node_affected.get(endpoint) {
              Some(roads) => roads.push(road_id)
              None => node_affected[endpoint] = [road_id]
            }
          }
        }
        edges.push({
          id: road_id,
          from: from.to_string(),
          to: to.to_string(),
          shape: [first, last],
        })
        let access = if suffix == "+" { forward } else { backward }
        let unknown_access = if suffix == "+" {
          forward_unknown
        } else {
          backward_unknown
        }
        if unknown_direction {
          uncertain[road_id] = true
          direction_affected.push(road_id)
        }
        if way_conditional ||
          unknown_access ||
          access is Some("destination" | "customers" | "delivery" | "permit") {
          uncertain[road_id] = true
          affected.push(road_id)
        }
      }
      if direction >= 0 && !access_denied(forward) {
        add(a, b, pa, pb, "+")
      }
      if direction <= 0 && !access_denied(backward) {
        add(b, a, pb, pa, "-")
      }
    }
    if unknown_direction {
      issues.push({
        relation_id: None,
        reason: "unknown or variable oneway on OSM way \{id}; static direction applied",
        affected_roads: direction_affected,
      })
    }
    if way_conditional ||
      forward_unknown ||
      backward_unknown ||
      !affected.is_empty() {
      issues.push({
        relation_id: None,
        reason: "conditional, unknown or limited access on OSM way \{id}",
        affected_roads: affected,
      })
    }
  }
  let turns : Array[TurnRule] = []
  let timed_turns : Array[ScheduledTurn] = []
  for node, incoming in barrier_incoming {
    for approach in incoming {
      for exit in index.outgoing.get(node).unwrap_or([]) {
        if exit.1.to != approach.from {
          turns.push({ kind: "no", edges: [approach.id, exit.1.id], })
        }
      }
    }
  }
  for node, affected in node_affected {
    issues.push({
      relation_id: None,
      reason: "conditional or uncertain access at OSM node \{node}",
      affected_roads: affected,
    })
  }
  for entity in document.entities {
    guard entity is @osm.Relation(id~, members~, tags~) else { continue }
    let tags = tags_map(tags)
    let relation_type = tags.get("type").unwrap_or("")
    if relation_type != "restriction" &&
      relation_type != "restriction:motorcar" &&
      relation_type != "restriction:motor_vehicle" &&
      relation_type != "restriction:vehicle" {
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
    let keys = [
      "restriction:motorcar", "restriction:motor_vehicle", "restriction:vehicle",
      "restriction",
    ]
    let base_key = keys.filter(key => tags.contains(key)).get(0)
    let conditional_keys = keys.filter(key => {
      tags.contains(key + ":conditional")
    })
    let kind = base_key.bind(key => tags.get(key)).unwrap_or("")
    let condition = conditional_keys
      .get(0)
      .bind(key => tags.get(key + ":conditional"))
    let conditional = condition is Some(_)
    let single_scope = conditional_keys.length() == 1 &&
      (base_key is None || base_key == conditional_keys.get(0))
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
    if single_scope &&
      condition is Some(value) &&
      parse_turn_condition(value) is Some((during, window)) &&
      (
        kind == "" ||
        kind == "none" ||
        kind.has_prefix("no_") ||
        kind.has_prefix("only_")
      ) &&
      (
        during == "none" ||
        during.has_prefix("no_") ||
        during.has_prefix("only_")
      ) {
      let base = if kind == "" || kind == "none" {
        Some([])
      } else {
        index.decode_turn(members, kind)
      }
      let conditional_rules = if during == "none" {
        Some([])
      } else {
        index.decode_turn(members, during)
      }
      if base is Some(normal) &&
        conditional_rules is Some(active) &&
        normal.iter().all(rule => rule.edges.length() == 2) &&
        active.iter().all(rule => rule.edges.length() == 2) {
        for rule in normal {
          let static_rule_index = Some(turns.length())
          turns.push(rule)
          timed_turns.push({
            rule,
            window,
            active_during: false,
            static_rule_index,
            relation_id: Some(id.to_string()),
          })
        }
        timed_turns.append(
          active.map(rule => {
            rule,
            window,
            active_during: true,
            static_rule_index: None,
            relation_id: Some(id.to_string()),
          }),
        )
        continue
      }
    }
    if kind.has_prefix("no_") || kind.has_prefix("only_") {
      match index.decode_turn(members, kind) {
        Some(values) => {
          turns.append(values)
          if !conditional {
            continue
          }
          issue = "conditional turn restriction; static rule applied"
        }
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
  { network, issues, timed_turns, }
}
