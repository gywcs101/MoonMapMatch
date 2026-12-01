///|
priv struct RoadSpan {
  edge : Int32
  start : Double
  end : Double
}

///|
priv struct Connection {
  length : Double
  turns : TurnState
  spans : Array[RoadSpan]
  time_uncertain : Bool
}

///|
priv struct SearchNode {
  edge : Int32
  turns : TurnState
  length : Double
  parent : Int32
  time_uncertain : Bool
}

///|
fn Network::connections(
  self : Network,
  start : Candidate,
  initial : TurnState,
  targets : Array[Candidate],
  limit : Double,
  budget : Int32,
  clock : TurnClock,
) -> (Array[Map[String, Connection]], Bool) {
  let results : Array[Map[String, Connection]] = Array::makei(
    targets.length(),
    _ => Map([]),
  )
  let by_edge : Map[Int32, Array[Int32]] = Map([])
  let road = self.edges[start.edge]
  // An arriving edge outside every rule interior has only its own starting
  // rules as state. Finding its shortest path settles all its continuations.
  let needs_multiple_states = targets
    .iter()
    .any(target => self.rule_interiors[target.edge])
  let mut found = 0
  for i, target in targets {
    match by_edge.get(target.edge) {
      Some(indices) => indices.push(i)
      None => by_edge[target.edge] = [i]
    }
    if start.edge == target.edge &&
      target.offset >= start.offset &&
      target.offset - start.offset <= limit {
      results[i][initial.key] = {
        length: target.offset - start.offset,
        turns: initial,
        spans: [{ edge: start.edge, start: start.offset, end: target.offset, }],
        time_uncertain: false,
      }
      found += 1
    }
  }
  let nodes : Array[SearchNode] = [
    {
      edge: start.edge,
      turns: initial,
      length: road.length - start.offset,
      parent: -1,
      time_uncertain: false,
    },
  ]
  let root_key = (start.edge, initial.key)
  let costs : Map[(Int32, String), Double] = Map([(root_key, nodes[0].length)])
  let queue : @queue.PriorityQueue[(Double, Int32)] = @queue.from_array([
    (-nodes[0].length, 0),
  ])
  let mut visited = 0
  let mut exhausted = false
  while queue.pop() is Some((_, index)) {
    if !needs_multiple_states && found == targets.length() {
      break
    }
    let node = nodes[index]
    if node.length > limit {
      break
    }
    if costs.get((node.edge, node.turns.key)) is Some(best) &&
      node.length > best {
      continue
    }
    if visited >= budget {
      exhausted = true
      break
    }
    visited += 1
    for next in self.outgoing[self.edges[node.edge].to] {
      guard self.enter_edge(node.turns, next) is Some(turns) else { continue }
      let (allowed, unknown) = self.scheduled_exit(node.edge, next, clock)
      guard allowed else { continue }
      let time_uncertain = node.time_uncertain || unknown
      if by_edge.get(next) is Some(indices) {
        for target_index in indices {
          let target = targets[target_index]
          let length = node.length + target.offset
          if length > limit {
            continue
          }
          let entries = results[target_index]
          if entries.get(turns.key) is Some(old) && old.length <= length {
            continue
          }
          if entries.is_empty() {
            found += 1
          }
          let spans : Array[RoadSpan] = [
            { edge: next, start: 0.0, end: target.offset, },
          ]
          let mut parent = index
          while parent >= 0 {
            let step = nodes[parent]
            spans.push({
              edge: step.edge,
              start: if parent == 0 {
                start.offset
              } else {
                0.0
              },
              end: self.edges[step.edge].length,
            })
            parent = step.parent
          }
          spans.rev_in_place()
          entries[turns.key] = { length, turns, spans, time_uncertain, }
        }
      }
      let length = node.length + self.edges[next].length
      if length > limit {
        continue
      }
      let key = (next, turns.key)
      if costs.get(key) is Some(best) && best <= length {
        continue
      }
      costs[key] = length
      queue.push((-length, nodes.length()))
      nodes.push({ edge: next, turns, length, parent: index, time_uncertain, })
    }
  }
  (results, exhausted)
}
