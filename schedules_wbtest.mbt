///|
test "overnight window uses the weekday on which it begins" {
  let (_, window) = parse_turn_condition("no_left_turn @ (Su 22:00-02:00)").unwrap()
  let restriction = {
    edge: 1,
    only: false,
    window,
    active_during: true,
    relation_id: None,
  }
  // 1970-01-05 01:00Z was Monday, within Sunday's overnight window.
  assert_eq(restriction.evaluate(Some((5820L, 5850L))), (true, false))
  assert_eq(restriction.evaluate(Some((5879L, 5880L))), (false, true))
  assert_eq(restriction.evaluate(Some((5880L, 5890L))), (false, false))
  assert_eq(restriction.evaluate(None), (false, true))
}

///|
test "unsupported calendar expressions cannot partially activate a condition" {
  assert_true(
    parse_turn_condition("none @ (Mo-Fr 07:00-09:00; PH off)") is None,
  )
  assert_true(
    parse_turn_condition("no_left_turn @ (Mo-Fr 24:01-01:00)") is None,
  )
  assert_true(parse_turn_condition("none @ (PH)") is None)
}
