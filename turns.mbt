///|
priv struct TurnState {
  progress : Array[(Int32, Int32)]
  key : String
}

///|
fn Network::enter_edge(
  self : Network,
  state : TurnState,
  edge : Int32,
) -> TurnState? {
  let next : Array[(Int32, Int32)] = []
  for pair in state.progress {
    let rule = self.rules[pair.0]
    let index = pair.1
    if rule.edges[index] == edge {
      if index + 1 == rule.edges.length() {
        if !rule.only {
          return None
        }
      } else {
        next.push((pair.0, index + 1))
      }
    } else if rule.only {
      return None
    }
  }
  if self.rule_starts.get(edge) is Some(starts) {
    for id in starts {
      next.push((id, 1))
    }
  }
  next.sort()
  let key = StringBuilder()
  let unique : Array[(Int32, Int32)] = []
  for pair in next {
    if unique.last() != Some(pair) {
      unique.push(pair)
      key.write_string("\{pair.0}:\{pair.1},")
    }
  }
  Some({ progress: unique, key: key.to_string(), })
}

///|
fn Network::initial_turn(self : Network, edge : Int32) -> TurnState {
  self.enter_edge({ progress: [], key: "", }, edge).unwrap()
}
