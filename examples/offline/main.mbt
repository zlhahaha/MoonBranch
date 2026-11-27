///|
fn main raise {
  let recipe =
    #|{"version":1,"schema":"helpdesk","max_rows":2,
    #| "tables":[{"name":"users","columns":["id","email"],"key":["id"],"foreign_keys":[]},
    #|           {"name":"tickets","columns":["id","owner"],"key":["id"],
    #|            "foreign_keys":[{"columns":["owner"],"parent":"users","references":["id"]}]}],
    #| "roots":[{"table":"tickets","keys":[["T42"]]}],
    #| "follow":[{"from":"users","child":"tickets","foreign_key":0}],
    #| "masks":[{"table":"users","column":"email","value":null}]}
  let snapshot =
    #|{"tables":{"users":[{"id":"U1","email":"owner@example.test"}],
    #| "tickets":[{"id":"T11","owner":"U1"},{"id":"T42","owner":"U1"}]}}
  let spec = @branch.parse_spec(recipe)
  let data = @branch.parse_dataset(snapshot)
  let branch = @branch.slice(spec, data)
  @branch.verify_branch(spec, branch)
  println(branch.to_json().stringify())
}
