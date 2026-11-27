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

///|
/// In a graph with one nullable parent per node, an upward walk either
/// reaches the candidate within N nodes or it has already repeated a node.
fn reaches_ancestor(
  parents : Array[Int32],
  start : Int32,
  candidate : Int32,
) -> Bool {
  let mut current = start
  for _ in 0..<parents.length() {
    if current == candidate {
      return true
    }
    if current == parents.length() {
      return false
    }
    current = parents[current]
  }
  false
}

///|
test "closure agrees with bounded ancestor walks for every three-node functional graph" {
  let nodes = [0, 1, 2]
  let id = fn(i : Int32) { Json::string(i.to_string()) }
  let table : Table = {
    name: "nodes",
    columns: ["id", "parent"],
    key: ["id"],
    foreign_keys: [
      { columns: ["parent"], parent: "nodes", references: ["id"], },
    ],
  }
  let edge : Follow = { from: "nodes", child: "nodes", foreign_key: 0, }
  // A base-four digit selects one of three parents or NULL for each row.
  for graph in 0..<64 {
    let parents = [graph % 4, graph / 4 % 4, graph / 16]
    let rows : Array[Map[String, Json]] = nodes
      .rev()
      .map(fn(i) {
        let parent = parents[i]
        {
          "id": id(i),
          "parent": if parent == 3 {
            Json::null()
          } else {
            id(parent)
          },
        }
      })
    let data : Dataset = { tables: { "nodes": rows }, }
    for bits in 1..<8 {
      let roots = nodes.filter(fn(i) { (bits & (1 << i)) != 0 })
      for follow in [false, true] {
        let spec : Spec = {
          version: 1,
          schema: "demo",
          max_rows: 3,
          masks: [],
          tables: [table],
          roots: [{ table: "nodes", keys: roots.map(fn(i) { [id(i)] }), }],
          follow: if follow {
            [edge]
          } else {
            []
          },
        }
        let expected = nodes.filter(fn(node) {
          roots.any(fn(root) {
            reaches_ancestor(parents, root, node) ||
            (follow && reaches_ancestor(parents, node, root))
          })
        })
        let selected = slice(spec, data).tables["nodes"].map(fn(row) {
          row["id"]
        })
        assert_eq(
          selected,
          expected.map(id),
          msg="graph=\{graph}, roots=\{bits}, follow=\{follow}",
        )
      }
    }
  }
}
