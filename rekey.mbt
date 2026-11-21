///|
#derive(FromJson, ToJson)
pub(all) struct RekeyPolicy {
  version : Int32
  tables : Array[RekeyTable]
}

///|
#derive(FromJson, ToJson)
pub(all) struct RekeyTable {
  table : String
  first : Int32
  prefix : String
}

///|
pub extend RekeyPolicy with @json.FromJson::{from_json}

///|
pub extend RekeyPolicy with @json.ToJson::{to_json}

///|
pub extend RekeyTable with @json.FromJson::{from_json}

///|
pub extend RekeyTable with @json.ToJson::{to_json}

///|
priv struct KeyRewrite {
  column : String
  row_ids : Map[String, Json]
}

///|
fn build_key_rewrites(
  spec : Spec,
  data : Dataset,
  policy : RekeyPolicy,
  catalog : Catalog,
) -> Map[String, KeyRewrite] raise BranchError {
  require(policy.version == 1, "unsupported rekey policy version")
  require(!policy.tables.is_empty(), "rekey policy needs at least one table")
  require(
    preflight(spec, catalog).compatible,
    "rekey requires a compatible catalog",
  )
  let by_name : Map[String, Table] = Map([])
  for table in spec.tables {
    by_name[table.name] = table
  }
  let metadata = catalog_index(catalog)
  let plan : Map[String, KeyRewrite] = Map([])
  for request in policy.tables {
    guard by_name.get(request.table) is Some(table) else {
      raise Invalid("rekey table is not declared")
    }
    require(!plan.contains(table.name), "duplicate rekey table")
    require(
      table.key.length() == 1,
      "rekey requires an individual primary key: \{table.name}",
    )
    require(request.first > 0, "rekey starting value must be positive")
    require(
      valid_name(request.prefix) || request.prefix == "",
      "rekey prefix must be a lowercase identifier",
    )
    let key_col = table.key[0]
    let col = columns_index(metadata[table.name])[key_col]
    let textual = col.type_name == "text"
    require(
      textual || ["smallint", "integer", "bigint"].contains(col.type_name),
      "rekey supports text or integer keys",
    )
    require(
      textual || request.prefix == "",
      "integer rekey does not allow a prefix",
    )
    require(
      !textual || !request.prefix.is_empty(),
      "text rekey requires a prefix",
    )
    let rows = data.tables[table.name]
    let upper = if col.type_name == "smallint" { 32767 } else { 2147483647 }
    require(
      rows.is_empty() || request.first <= upper - (rows.length() - 1),
      "rekey sequence exceeds column range",
    )
    let row_ids : Map[String, Json] = Map([])
    for i, row in rows {
      if row_key(row, table.key) is Some(key) {
        row_ids[key] = Json::string("\{request.prefix}\{request.first + i}")
      }
    }
    plan[table.name] = { column: key_col, row_ids, }
  }
  plan
}

///|
fn validate_rekey_graph(
  spec : Spec,
  plan : Map[String, KeyRewrite],
  catalog : Catalog,
) -> Unit raise BranchError {
  let metadata = catalog_index(catalog)
  for table in spec.tables {
    let columns = columns_index(metadata[table.name])
    let writable : Map[String, Bool] = Map([])
    if plan.get(table.name) is Some(own) {
      writable[own.column] = true
    }
    for fk in table.foreign_keys {
      if plan.contains(fk.parent) {
        require(
          fk.columns.length() == 1,
          "rekey requires a single-column foreign key",
        )
        let col = fk.columns[0]
        require(
          !table.key.contains(col),
          "rekey cannot change a foreign key that participates in the child's primary key",
        )
        require(
          !writable.contains(col),
          "rekey cannot update a shared foreign key column",
        )
        let parent = columns_index(metadata[fk.parent])[plan[fk.parent].column]
        require(
          columns[col].type_name == parent.type_name,
          "rekey requires identical parent and child key types",
        )
        writable[col] = true
      }
    }
    for fk in table.foreign_keys {
      if !plan.contains(fk.parent) {
        require(
          !fk.columns.any(fn(col) { writable.contains(col) }),
          "rekey would also modify a foreign key to an unselected parent",
        )
      }
    }
  }
}

///|
fn rewrite_table_keys(
  table : Table,
  rows : Array[Map[String, Json]],
  plan : Map[String, KeyRewrite],
) -> Array[Map[String, Json]] {
  let result : Array[Map[String, Json]] = []
  for original in rows {
    let row = original.copy()
    if plan.get(table.name) is Some(rewrite) &&
      row_key(original, table.key) is Some(key) {
      row[rewrite.column] = rewrite.row_ids[key]
    }
    for fk in table.foreign_keys {
      if plan.get(fk.parent) is Some(rewrite) &&
        row_key(original, fk.columns) is Some(key) {
        row[fk.columns[0]] = rewrite.row_ids[key]
      }
    }
    result.push(row)
  }
  result
}

///|
fn rewrite_root_keys(
  spec : Spec,
  plan : Map[String, KeyRewrite],
) -> Array[Root] {
  spec.roots.map(fn(root) {
    if plan.get(root.table) is Some(rewrite) {
      let keys = root.keys.map(fn(key) {
        [rewrite.row_ids[Json::array(key).stringify()]]
      })
      { table: root.table, keys, }
    } else {
      root
    }
  })
}

///|
/// Replace test identifiers deterministically across all selected FK edges.
/// The mapping is deliberately not returned or stored. This preserves
/// links but is not a guarantee of anonymity.
pub fn rekey_branch(
  spec : Spec,
  data : Dataset,
  policy : RekeyPolicy,
  catalog : Catalog,
) -> (Spec, Dataset) raise BranchError {
  verify_branch(spec, data)
  let plan = build_key_rewrites(spec, data, policy, catalog)
  validate_rekey_graph(spec, plan, catalog)
  let tables : Map[String, Array[Map[String, Json]]] = Map([])
  for table in spec.tables {
    tables[table.name] = rewrite_table_keys(
      table,
      data.tables[table.name],
      plan,
    )
  }
  let new_spec = { ..spec, roots: rewrite_root_keys(spec, plan), }
  let transformed = { tables, }
  let output = canonical_dataset(new_spec, index_rows(new_spec, transformed))
  verify_branch(new_spec, output)
  (new_spec, output)
}
