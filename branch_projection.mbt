///|
#derive(FromJson, ToJson)
pub(all) struct BranchProjection {
  version : Int32
  tables : Array[ScopeTable]
  roots : Array[Root]
  max_rows : Int32
}

///|
pub extend BranchProjection with @json.FromJson::{from_json}

///|
pub extend BranchProjection with @json.ToJson::{to_json}

///|
fn projected_tables(
  previous : Spec,
  selected : Array[ScopeTable],
) -> Array[Table] raise BranchError {
  let index : Map[String, Table] = Map([])
  let approved : Map[String, Bool] = Map([])
  for table in previous.tables {
    index[table.name] = table
  }
  for table in selected {
    require(!approved.contains(table.name), "duplicate projected table")
    approved[table.name] = true
  }
  let tables : Array[Table] = []
  for request in selected {
    guard index.get(request.name) is Some(table) else {
      raise Invalid("projection cannot add a table")
    }
    require(
      names_in(request.columns, table.columns),
      "projection cannot add or repeat columns",
    )
    for key in table.key {
      require(
        request.columns.contains(key),
        "projection must retain the primary key",
      )
    }
    for fk in table.foreign_keys {
      require(
        approved.contains(fk.parent),
        "projection cannot omit a referenced table",
      )
      for col in fk.columns {
        require(
          request.columns.contains(col),
          "projection must retain foreign key columns",
        )
      }
    }
    tables.push({ ..table, columns: request.columns, })
  }
  tables
}

///|
fn copy_projection(tables : Array[Table], data : Dataset) -> Dataset {
  let result : Map[String, Array[Map[String, Json]]] = Map([])
  for table in tables {
    result[table.name] = data.tables[table.name].map(fn(row) {
      let out : Map[String, Json] = Map([])
      for column in table.columns {
        out[column] = row[column]
      }
      out
    })
  }
  { tables: result, }
}

///|
/// Reduce columns and tables of a verified artifact without touching its
/// source database. Every projected key and outgoing relationship must still
/// be declared, even if the current artifact happens to have no linked rows.
pub fn project_branch(
  previous : Spec,
  data : Dataset,
  requested : BranchProjection,
) -> (Spec, Dataset) raise BranchError {
  verify_branch(previous, data)
  require(requested.version == 1, "unsupported projection version")
  require(!requested.tables.is_empty(), "projection needs at least one table")
  require(
    requested.max_rows > 0 && requested.max_rows <= previous.max_rows,
    "projection cannot increase the original row budget",
  )
  let tables = projected_tables(previous, requested.tables)
  let indexed : Map[String, Table] = Map([])
  for table in tables {
    indexed[table.name] = table
  }
  let masks = previous.masks.filter(fn(mask) {
    indexed.get(mask.table) is Some(table) &&
    table.columns.contains(mask.column)
  })
  let follow = previous.follow.filter(fn(edge) {
    indexed.contains(edge.child) && indexed.contains(edge.from)
  })
  let next = freeze_roots(
    { ..previous, tables, masks, follow, max_rows: requested.max_rows, },
    requested.roots,
  )
  let reduced = slice(next, copy_projection(tables, data))
  verify_branch(next, reduced)
  (next, reduced)
}
