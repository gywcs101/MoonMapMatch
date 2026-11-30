///|
test "resolve a turn with several directed pieces and two via ways" {
  let index : OsmIndex = { parts: Map([]), outgoing: Map([]), }
  index.register(10L, { id: "a", from: 0L, to: 1L, })
  index.register(20L, { id: "b", from: 1L, to: 2L, })
  index.register(20L, { id: "b-bank", from: 2L, to: 1L, })
  index.register(20L, { id: "c", from: 2L, to: 3L, })
  index.register(30L, { id: "d", from: 3L, to: 4L, })
  index.register(40L, { id: "e", from: 4L, to: 5L, })
  assert_eq(
    index.resolve_turn(10L, 40L, None, [20L, 30L], "no_left_turn"),
    Some(["a", "b", "c", "d", "e"]),
  )
}

///|
test "ambiguous or disconnected static relations are not guessed" {
  let index : OsmIndex = { parts: Map([]), outgoing: Map([]), }
  index.register(10L, { id: "a", from: 0L, to: 1L, })
  index.register(10L, { id: "a2", from: 9L, to: 1L, })
  index.register(20L, { id: "b", from: 1L, to: 2L, })
  assert_true(
    index.resolve_turn(10L, 20L, Some(1L), [], "only_right_turn") is None,
  )
  assert_true(
    index.resolve_turn(10L, 20L, None, [99L], "no_right_turn") is None,
  )
}
