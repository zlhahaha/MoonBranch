///|
fn scenario() -> (Spec, Dataset) raise {
  let recipe =
    #|{"version":1,"schema":"shop","max_rows":4,"masks":[],
    #|"tables":[{"name":"users","columns":["id","email"],"key":["id"],"foreign_keys":[]},
    #|{"name":"orders","columns":["tenant","id","buyer"],"key":["tenant","id"],"foreign_keys":[{"columns":["buyer"],"parent":"users","references":["id"]}]},
    #|{"name":"items","columns":["id","tenant","order_id"],"key":["id"],"foreign_keys":[{"columns":["tenant","order_id"],"parent":"orders","references":["tenant","id"]}]}],
    #|"roots":[{"table":"orders","keys":[["eu","1"]]}],
    #|"follow":[{"from":"orders","child":"items","foreign_key":0},{"from":"users","child":"orders","foreign_key":0}]}
  let raw =
    #|{"tables":{"users":[{"id":"u","email":"private@example.test"}],
    #|"orders":[{"id":"1","buyer":"u","tenant":"us"},{"id":"1","tenant":"eu","buyer":"u"}],
    #|"items":[{"id":"b","tenant":"eu","order_id":"1"},{"id":"a","tenant":"eu","order_id":"1"},
    #|{"id":"c","tenant":"us","order_id":"1"},{"id":"d","tenant":"eu","order_id":null}]}}
  (parse_spec(recipe), parse_dataset(raw))
}

///|
test "builds closure without expanding unrelated orders of the same buyer" {
  let (spec, data) = scenario()
  let result = slice(spec, data)
  assert_eq(result.tables["orders"].length(), 1)
  assert_eq(result.tables["users"].length(), 1)
  assert_eq(result.tables["items"].map(fn(row) { row["id"].stringify() }), [
    "\"a\"", "\"b\"",
  ])
  data.tables["items"] = data.tables["items"].rev()
  assert_eq(result.tables["items"], slice(spec, data).tables["items"])
}

///|
test "refuses missing parents and rejects an over-budget closure" {
  let (spec, data) = scenario()
  let large = Ok(slice({ ..spec, max_rows: 3, }, data)) catch { e => Err(e) }
  assert_true(large is Err(Invalid("slice exceeds max_rows")))
  data.tables["users"] = []
  let missing = Ok(slice(spec, data)) catch { e => Err(e) }
  assert_true(
    missing is Err(Invalid("root or referenced row not found in users")),
  )
}
