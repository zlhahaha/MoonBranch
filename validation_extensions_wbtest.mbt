///|
test "decode CSV without confusing literal null sentinel and SQL null" {
  let records = read_csv("a,b\r\n\"\\N\",\\N\r\n\"\",\"a,b\"\r\n", 4, 2)
  let first = csv_to_row(records[1], ["a", "b"])
  let second = csv_to_row(records[2], ["a", "b"])
  assert_true(first["a"] is String("\\N"))
  assert_true(first["b"] is Null)
  assert_true(second["a"] is String(""))
  assert_true(second["b"] is String("a,b"))
}

///|
test "CSV rejects malformed and oversized input" {
  for csv in ["\"missing", "a\r", "\"a\"extra", "a,\"b\"\na,\"b\""] {
    let result = Ok(read_csv(csv, 1, 2)) catch {
      Invalid(message) => Err(message)
    }
    assert_true(result is Err(_))
  }
}

///|
test "bounded type changes do not confuse scale and integral capacity" {
  assert_true(guaranteed_widening("numeric(8,2)", "numeric(10,3)"))
  assert_false(guaranteed_widening("numeric(8,2)", "numeric(8,3)"))
  assert_true(guaranteed_widening("character varying(8)", "text"))
  assert_false(guaranteed_widening("text", "character varying(8)"))
}

///|
test "probe overflow is not equivalent to an empty successful result" {
  let a : ProbeResult = { name: "actual", groups: [], overflow: true, }
  let b : ProbeResult = { name: "actual", groups: [], overflow: false, }
  let result = compare_probes([a], [b])
  assert_false(result.passed)
  assert_eq(result.cases[0].status, "overflow")
}

///|
test "selection validates root scopes and mask filters" {
  let (spec, _) = scenario()
  let secured = {
    ..spec,
    masks: [{ table: "users", column: "email", value: Json::string("safe"), }],
  }
  let query : RootQuery = {
    table: "users",
    all: [{ column: "email", operator: "eq", values: [Json::string("test")], }],
    order: [],
    limit: 1,
  }
  let report = Ok(select_roots_sql(secured, { version: 1, queries: [query], })) catch {
    Invalid(message) => Err(message)
  }
  assert_true(report is Err("predicates cannot inspect masked columns"))
}
