///|
fn key_object(columns : Array[String], prefix : String) -> String {
  let items : Array[String] = []
  for col in columns {
    items.push(literal(col))
    items.push("\{prefix}.\{ident(col)}::text")
  }
  "jsonb_build_object(\{items.join(", ")})"
}

///|
fn same_columns(
  left : Array[String],
  right : Array[String],
  a : String,
  b : String,
) -> String {
  let tests : Array[String] = []
  for i, col in left {
    tests.push("\{a}.\{ident(col)} = \{b}.\{ident(right[i])}")
  }
  tests.join(" AND ")
}

///|
fn key_record(name : String, key : String) -> String {
  "jsonb_populate_record(NULL::\{name}, \{key})"
}

///|
/// Discover only reachable rows inside PostgreSQL. The returned dataset still
/// passes through the independent in-memory slicer before it is stored.
pub fn indexed_capture_sql(spec : Spec) -> String raise BranchError {
  validate(spec)
  let tables : Map[String, Table] = Map([])
  for table in spec.tables {
    tables[table.name] = table
  }
  let roots : Array[String] = []
  for source in spec.roots {
    let table = tables[source.table]
    let name = qualified(spec.schema, table.name)
    let objects : Array[Json] = []
    for values in source.keys {
      let fields : Map[String, Json] = Map([])
      for i, col in table.key {
        fields[col] = values[i]
      }
      objects.push(@json.ToJson::to_json(fields))
    }
    let entries = literal(Json::array(objects).stringify())
    let requested = key_record(name, "request.key")
    let pk = key_object(table.key, "t")
    let join_on = same_columns(table.key, table.key, "t", "k")
    roots.push(
      "SELECT \{literal(table.name)}::text, \{pk}, true FROM jsonb_array_elements(\{entries}::jsonb) AS request(key) CROSS JOIN LATERAL \{requested} k JOIN \{name} t ON \{join_on} WHERE \{pk} = request.key",
    )
  }
  let edges : Array[String] = ["SELECT w.name, w.key, w.expand WHERE false"]
  for child in spec.tables {
    let child_name = qualified(spec.schema, child.name)
    let record = key_record(
      child_name,
      "CASE WHEN w.name = \{literal(child.name)} THEN w.key END",
    )
    for fk in child.foreign_keys {
      let parent = tables[fk.parent]
      let parent_name = qualified(spec.schema, parent.name)
      let current = same_columns(child.key, child.key, "c", "k")
      let join_on = same_columns(fk.columns, fk.references, "c", "p")
      edges.push(
        "SELECT \{literal(parent.name)}, \{key_object(parent.key, "p")}, false FROM \{record} k JOIN \{child_name} c ON \{current} JOIN \{parent_name} p ON \{join_on} WHERE w.name = \{literal(child.name)}",
      )
    }
  }
  for edge in spec.follow {
    let child = tables[edge.child]
    let parent = tables[edge.from]
    let fk = child.foreign_keys[edge.foreign_key]
    let child_name = qualified(spec.schema, child.name)
    let parent_name = qualified(spec.schema, parent.name)
    let record = key_record(
      parent_name,
      "CASE WHEN w.name = \{literal(parent.name)} THEN w.key END",
    )
    let join_on = same_columns(fk.columns, fk.references, "c", "k")
    edges.push(
      "SELECT \{literal(child.name)}, \{key_object(child.key, "c")}, true FROM \{record} k JOIN \{child_name} c ON \{join_on} WHERE w.expand AND w.name = \{literal(parent.name)}",
    )
  }
  let outputs : Array[String] = []
  for table in spec.tables {
    let name = qualified(spec.schema, table.name)
    let fields = capture_fields(spec, table)
    let record = key_record(
      name,
      "CASE WHEN s.name = \{literal(table.name)} THEN s.key END",
    )
    let join_on = same_columns(table.key, table.key, "t", "k")
    outputs.push(
      "SELECT \{literal(table.name)} AS name, COALESCE(json_agg(r.*), '[]'::json) AS rows FROM (SELECT \{fields} FROM selected s CROSS JOIN LATERAL \{record} k JOIN \{name} t ON \{join_on} WHERE s.name = \{literal(table.name)} AND NOT b.overflow) r",
    )
  }
  let root_sql = roots.join("\nUNION ALL\n")
  let edge_sql = edges.join("\nUNION ALL\n")
  let output_sql = outputs.join("\nUNION ALL\n")
  // Each unique row can have at most two states. Reading 2B+1 states
  // therefore proves more than B distinct rows without completing the walk.
  let body =
    $|WITH RECURSIVE walk(name, key, expand) AS (
    $|  (\{root_sql})
    $|  UNION
    $|  SELECT e.* FROM walk w CROSS JOIN LATERAL (\{edge_sql}) e
    $|), selected AS MATERIALIZED (
    $|  SELECT DISTINCT name, key FROM (SELECT * FROM walk LIMIT (2::bigint * \{spec.max_rows} + 1)) bounded
    $|), budget AS (
    $|  SELECT count(*) > \{spec.max_rows} AS overflow FROM selected
    $|)
    $|SELECT json_build_object('overflow', b.overflow, 'tables',
    $|  (SELECT json_object_agg(name, rows) FROM (\{output_sql}) snapshots))
    $|FROM budget b;
  snapshot_sql(spec, body)
}
