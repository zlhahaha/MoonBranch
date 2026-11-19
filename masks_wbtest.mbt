///|
test "mask replaces sensitive output without altering the source" {
  let (spec, data) = scenario()
  let spec = {
    ..spec,
    masks: [{ table: "users", column: "email", value: "masked@example.test", }],
  }
  let branch = slice(spec, data)
  assert_eq(
    branch.tables["users"][0]["email"],
    Json::string("masked@example.test"),
  )
  assert_eq(
    data.tables["users"][0]["email"],
    Json::string("private@example.test"),
  )
}

///|
test "validation prohibits masking foreign keys" {
  let (spec, _) = scenario()
  let spec = {
    ..spec,
    masks: [{ table: "orders", column: "buyer", value: Json::null(), }],
  }
  let result = Ok(validate(spec)) catch { e => Err(e) }
  assert_true(
    result
    is Err(Invalid("mask cannot change a primary or foreign key: orders.buyer")),
  )
}
