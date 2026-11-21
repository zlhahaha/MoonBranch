///|
#derive(FromJson, ToJson)
pub(all) struct RootPredicate {
  column : String
  operator : String
  values : Array[Json]
}

///|
#derive(FromJson, ToJson)
pub(all) struct RootQuery {
  table : String
  all : Array[RootPredicate]
  order : Array[RootSort]
  limit : Int32
}

///|
#derive(FromJson, ToJson)
pub(all) struct RootSort {
  column : String
  direction : String
  nulls : String
}

///|
#derive(FromJson, ToJson)
pub(all) struct RootSelection {
  version : Int32
  queries : Array[RootQuery]
}

///|
pub extend RootPredicate with @json.FromJson::{from_json}

///|
pub extend RootPredicate with @json.ToJson::{to_json}

///|
pub extend RootQuery with @json.FromJson::{from_json}

///|
pub extend RootQuery with @json.ToJson::{to_json}

///|
pub extend RootSort with @json.FromJson::{from_json}

///|
pub extend RootSort with @json.ToJson::{to_json}

///|
pub extend RootSelection with @json.FromJson::{from_json}

///|
pub extend RootSelection with @json.ToJson::{to_json}

///|
fn predicate_operator(operator : String) -> String? {
  match operator {
    "eq" => Some("=")
    "ne" => Some("<>")
    "lt" => Some("<")
    "lte" => Some("<=")
    "gt" => Some(">")
    "gte" => Some(">=")
    _ => None
  }
}

///|
fn predicate_literal(v : Json) -> String raise BranchError {
  guard v is String(text) && safe_input(v) else {
    raise Invalid("predicate values must be non-null PostgreSQL input text")
  }
  literal(text)
}

///|
fn predicate_sql(
  clause : RootPredicate,
  table : Table,
) -> String raise BranchError {
  require(
    table.columns.contains(clause.column),
    "root predicate column must be selected",
  )
  let col = "t.\{ident(clause.column)}"
  match clause.operator {
    "null" | "not-null" => {
      require(clause.values.is_empty(), "null predicate does not accept values")
      "\{col} IS \{if clause.operator == "null" { "NULL" } else { "NOT NULL" }}"
    }
    "in" | "not-in" => {
      require(
        !clause.values.is_empty() && clause.values.length() <= 100,
        "membership predicate needs 1 to 100 values",
      )
      let values : Array[String] = []
      for item in clause.values {
        values.push(predicate_literal(item))
      }
      "\{col} \{if clause.operator == "in" { "IN" } else { "NOT IN" }} (\{values.join(", ")})"
    }
    "between" => {
      require(clause.values.length() == 2, "between requires two bounds")
      "\{col} BETWEEN \{predicate_literal(clause.values[0])} AND \{predicate_literal(clause.values[1])}"
    }
    op => {
      guard predicate_operator(op) is Some(sql) else {
        raise Invalid("unsupported root predicate operator")
      }
      require(clause.values.length() == 1, "comparison requires one value")
      "\{col} \{sql} \{predicate_literal(clause.values[0])}"
    }
  }
}

///|
fn query_order(
  query : RootQuery,
  table : Table,
  spec : Spec,
) -> String raise BranchError {
  let seen : Map[String, Bool] = Map([])
  let parts : Array[String] = []
  for field in query.order {
    require(
      table.columns.contains(field.column),
      "sort column must be selected",
    )
    require(
      mask_value(spec, table.name, field.column) is None,
      "sort cannot inspect a masked column",
    )
    require(!seen.contains(field.column), "duplicate root sort column")
    seen[field.column] = true
    let direction = match field.direction {
      "asc" => "ASC"
      "desc" => "DESC"
      _ => raise Invalid("invalid root sort direction")
    }
    let nulls = match field.nulls {
      "first" => "NULLS FIRST"
      "last" => "NULLS LAST"
      _ => raise Invalid("invalid root null ordering")
    }
    parts.push("t.\{ident(field.column)} \{direction} \{nulls}")
  }
  for key in table.key {
    if !seen.contains(key) {
      parts.push("t.\{ident(key)} ASC")
    }
  }
  parts.join(", ")
}

///|
fn root_query_sql(
  query : RootQuery,
  table : Table,
  spec : Spec,
) -> String raise BranchError {
  require(
    query.limit > 0 && query.limit <= spec.max_rows,
    "root limit outside recipe budget",
  )
  require(
    query.all.length() <= 32 && query.order.length() <= 16,
    "root selection too complex",
  )
  let conditions : Array[String] = []
  for condition in query.all {
    require(
      mask_value(spec, table.name, condition.column) is None,
      "predicates cannot inspect masked columns",
    )
    conditions.push(predicate_sql(condition, table))
  }
  let where_part = if conditions.is_empty() {
    "TRUE"
  } else {
    conditions.join(" AND ")
  }
  let order = query_order(query, table, spec)
  let name = qualified(spec.schema, table.name)
  let values = table.key.map(fn(key) { "t.\{ident(key)}::text" }).join(", ")
  "SELECT json_build_object('table', \{literal(table.name)}, 'keys', COALESCE(json_agg(r.key ORDER BY r.ord), '[]'::json)) AS result FROM (SELECT json_build_array(\{values}) AS key, row_number() OVER (ORDER BY \{order}) AS ord FROM \{name} AS t WHERE \{where_part} ORDER BY \{order} LIMIT \{query.limit}) AS r"
}

///|
/// Resolve typed root filters within one consistent snapshot. The output
/// contains keys only. A later capture is a separate snapshot.
pub fn select_roots_sql(
  spec : Spec,
  selection : RootSelection,
) -> String raise BranchError {
  validate(spec)
  require(selection.version == 1, "unsupported root selection version")
  require(
    !selection.queries.is_empty() && selection.queries.length() <= 64,
    "root selection needs 1 to 64 queries",
  )
  let queries : Array[String] = []
  let by_name : Map[String, Table] = Map([])
  for table in spec.tables {
    by_name[table.name] = table
  }
  for pos, query in selection.queries {
    guard by_name.get(query.table) is Some(table) else {
      raise Invalid("root query references an undeclared table")
    }
    let sql = root_query_sql(query, table, spec)
    queries.push("SELECT \{pos} AS ord, q.result FROM (\{sql}) AS q")
  }
  let runs = queries.join("\nUNION ALL\n")
  snapshot_sql(
    spec,
    "SELECT json_agg(s.result ORDER BY s.ord) FROM (\{runs}) AS s;",
  )
}

///|
/// Freeze a selection into an ordinary recipe. No raw filters survive in the
/// branch artifact, so it remains replayable without the source database.
pub fn freeze_roots(spec : Spec, roots : Array[Root]) -> Spec raise BranchError {
  let dedup : Map[(String, String), Bool] = Map([])
  let result : Array[Root] = []
  let mut total = 0
  for root in roots {
    let selected : Array[Array[Json]] = []
    for key in root.keys {
      let identity = (root.table, Json::array(key).stringify())
      if !dedup.contains(identity) {
        dedup[identity] = true
        total += 1
        selected.push(key)
      }
    }
    if !selected.is_empty() {
      result.push({ table: root.table, keys: selected, })
    }
  }
  require(total > 0, "root filters matched no records")
  require(total <= spec.max_rows, "resolved roots exceed recipe budget")
  let frozen = { ..spec, roots: result, }
  validate(frozen)
  frozen
}
