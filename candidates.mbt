///|
priv struct Candidate {
  edge : Int32
  offset : Double
  point : XY
  error_m : Double
}

///|
fn Network::candidates(
  self : Network,
  point : XY,
  radius : Double,
  count : Int32,
) -> Array[Candidate] {
  let best : Map[Int32, Candidate] = Map([])
  let visited : Map[(Int32, Int32), Bool] = Map([])
  fn consider(i : Int32, j : Int32) {
    if visited.contains((i, j)) {
      return
    }
    visited[(i, j)] = true
    let road = self.edges[i]
    if road.length < 0.001 {
      return
    }
    let a = road.shape[j]
    let b = road.shape[j + 1]
    let dx = b.x - a.x
    let dy = b.y - a.y
    let square = dx * dx + dy * dy
    let t = if square == 0.0 {
      0.0
    } else {
      (((point.x - a.x) * dx + (point.y - a.y) * dy) / square).max(0.0).min(1.0)
    }
    let snap : XY = { x: a.x + t * dx, y: a.y + t * dy, }
    let error_m = distance(point, snap)
    if error_m > radius {
      return
    }
    if best.get(i) is Some(prev) && prev.error_m <= error_m {
      return
    }
    best[i] = {
      edge: i,
      offset: road.offsets[j] + t * square.sqrt(),
      point: snap,
      error_m,
    }
  }
  for x in cell(point.x - radius)..<(cell(point.x + radius) + 1) {
    for y in cell(point.y - radius)..<(cell(point.y + radius) + 1) {
      if self.cells.get((x, y)) is Some(items) {
        for item in items {
          consider(item.0, item.1)
        }
      }
    }
  }
  for item in self.long_segments {
    consider(item.0, item.1)
  }
  let result = best.values().to_array()
  result.sort_by((a, b) => {
    let by_error = a.error_m.compare(b.error_m)
    if by_error != 0 {
      by_error
    } else {
      a.edge.compare(b.edge)
    }
  })
  Array::makei(result.length().min(count), i => result[i])
}
