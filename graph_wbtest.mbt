///|
test "cycles stop, while a dependency reached later via a follow edge can expand" {
  let raw =
    #|{"version":1,"schema":"demo","max_rows":5,"masks":[],
    #|"tables":[
    #|  {"name":"nodes","columns":["id","parent"],"key":["id"],"foreign_keys":[{"columns":["parent"],"parent":"nodes","references":["id"]}]},
    #|  {"name":"labels","columns":["id","node"],"key":["id"],"foreign_keys":[{"columns":["node"],"parent":"nodes","references":["id"]}]}],
    #|"roots":[{"table":"nodes","keys":[["a"]]}],
    #|"follow":[{"from":"nodes","child":"nodes","foreign_key":0},{"from":"nodes","child":"labels","foreign_key":0}]}
  let snapshot =
    #|{"tables":{"nodes":[{"id":"a","parent":"b"},{"id":"b","parent":"a"},{"id":"c","parent":null}],
    #|"labels":[{"id":"l","node":"b"},{"id":"other","node":"c"}]}}
  let result = slice(parse_spec(raw), parse_dataset(snapshot))
  assert_eq(result.tables["nodes"].length(), 2)
  assert_eq(result.tables["labels"].length(), 1)
  assert_eq(result.tables["labels"][0]["id"], Json::string("l"))
}

///|
test "branch verification refuses extraneous rows even when they have valid parents" {
  let (spec, data) = scenario()
  let result = slice(spec, data)
  result.tables["orders"].push(data.tables["orders"][0])
  let verdict = Ok(verify_branch({ ..spec, max_rows: 5, }, result)) catch {
    error => Err(error)
  }
  assert_true(
    verdict is Err(Invalid("branch has extra, unsorted, or unmasked rows")),
  )
}
