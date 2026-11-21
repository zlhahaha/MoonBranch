///|
#derive(FromJson, ToJson)
pub(all) struct DeltaRow {
  key : Array[Json]
  before : Map[String, Json]?
  after : Map[String, Json]?
}

///|
#derive(FromJson, ToJson)
pub(all) struct DeltaTable {
  table : String
  rows : Array[DeltaRow]
}

///|
#derive(FromJson, ToJson)
pub(all) struct Delta {
  version : Int32
  original_recipe : Spec
  candidate_recipe : Spec
  tables : Array[DeltaTable]
}

///|
pub extend DeltaRow with @json.FromJson::{from_json}

///|
pub extend DeltaRow with @json.ToJson::{to_json}

///|
pub extend DeltaTable with @json.FromJson::{from_json}

///|
pub extend DeltaTable with @json.ToJson::{to_json}

///|
pub extend Delta with @json.FromJson::{from_json}

///|
pub extend Delta with @json.ToJson::{to_json}

///|
fn row_key_values(table : Table, row : Map[String, Json]) -> Array[Json] {
  table.key.map(fn(col) { row[col] })
}

///|
fn delta_rows(
  table : Table,
  previous : Map[String, Map[String, Json]],
  next : Map[String, Map[String, Json]],
) -> Array[DeltaRow] {
  let result : Array[DeltaRow] = []
  for id, row in previous {
    match next.get(id) {
      None =>
        result.push({
          key: row_key_values(table, row),
          before: Some(row),
          after: None,
        })
      Some(new_row) if new_row != row =>
        result.push({
          key: row_key_values(table, row),
          before: Some(row),
          after: Some(new_row),
        })
      _ => ()
    }
  }
  for id, row in next {
    if !previous.contains(id) {
      result.push({
        key: row_key_values(table, row),
        before: None,
        after: Some(row),
      })
    }
  }
  result.sort_by(fn(a, b) {
    Json::array(a.key).stringify().compare(Json::array(b.key).stringify())
  })
  result
}

///|
/// Produce a reversible patch for two complete branches. Unlike the summary
/// comparison, this patch contains data and should be protected as a branch.
pub fn create_delta(
  original_recipe : Spec,
  original : Dataset,
  candidate_recipe : Spec,
  candidate : Dataset,
) -> Delta raise BranchError {
  let report = compare_branches(
    original_recipe, original, candidate_recipe, candidate,
  )
  require(report.comparable, "cannot create delta across incompatible recipes")
  let old_index = index_rows(original_recipe, original)
  let new_index = index_rows(candidate_recipe, candidate)
  let tables : Array[DeltaTable] = []
  for table in original_recipe.tables {
    let rows = delta_rows(table, old_index[table.name], new_index[table.name])
    if !rows.is_empty() {
      tables.push({ table: table.name, rows, })
    }
  }
  { version: 1, original_recipe, candidate_recipe, tables, }
}

///|
fn validate_delta_row(
  table : Table,
  row : Map[String, Json],
  key : String,
) -> Unit raise BranchError {
  require(
    row.length() == table.columns.length(),
    "delta row shape differs from recipe",
  )
  for col in table.columns {
    require(
      row.get(col) is Some(value) && safe_input(value),
      "invalid delta column in \{table.name}",
    )
  }
  require(
    row_key(row, table.key) == Some(key),
    "delta row identity does not match its key",
  )
}

///|
fn apply_delta_rows(
  table : Table,
  current : Map[String, Map[String, Json]],
  rows : Array[DeltaRow],
  reverse : Bool,
) -> Unit raise BranchError {
  let seen : Map[String, Bool] = Map([])
  for change in rows {
    require(
      change.key.length() == table.key.length() &&
      change.key.all(fn(v) { v is String(_) && safe_input(v) }),
      "invalid delta key",
    )
    let key = Json::array(change.key).stringify()
    require(!seen.contains(key), "duplicate delta key: \{table.name}")
    seen[key] = true
    require(change.before != change.after, "delta contains an empty row change")
    let expected = if reverse { change.after } else { change.before }
    let proposed = if reverse { change.before } else { change.after }
    if expected is Some(row) {
      validate_delta_row(table, row, key)
    }
    if proposed is Some(row) {
      validate_delta_row(table, row, key)
    }
    require(
      current.get(key) == expected,
      "delta does not match base row in \{table.name}",
    )
    match proposed {
      Some(row) => current[key] = row
      None => current.remove(key)
    }
  }
}

///|
fn canonical_dataset(
  recipe : Spec,
  indexed : Map[String, Map[String, Map[String, Json]]],
) -> Dataset {
  let tables : Map[String, Array[Map[String, Json]]] = Map([])
  for table in recipe.tables {
    let rows : Array[Map[String, Json]] = []
    let keys = indexed[table.name].keys().collect()
    keys.sort()
    for key in keys {
      let original = indexed[table.name][key]
      let ordered : Map[String, Json] = Map([])
      for col in table.columns {
        ordered[col] = original[col]
      }
      rows.push(ordered)
    }
    tables[table.name] = rows
  }
  { tables, }
}

///|
/// Apply or reverse the delta offline. Require the supplied branch to match
/// the starting recipe and the caller to bind whole-artifact digests.
pub fn apply_delta(
  branch_recipe : Spec,
  branch : Dataset,
  delta : Delta,
  reverse~ : Bool = false,
) -> (Spec, Dataset) raise BranchError {
  require(delta.version == 1, "unsupported delta version")
  let original = if reverse {
    delta.candidate_recipe
  } else {
    delta.original_recipe
  }
  let destination = if reverse {
    delta.original_recipe
  } else {
    delta.candidate_recipe
  }
  verify_branch(branch_recipe, branch)
  validate(original)
  validate(destination)
  require(
    branch_recipe.to_json() == original.to_json(),
    "delta recipe does not match base",
  )
  require(
    !recipe_diff(original, destination).any(fn(f) { f.level == "error" }),
    "delta contains incompatible recipes",
  )
  let indexed = index_rows(branch_recipe, branch)
  let declared : Map[String, Table] = Map([])
  for table in original.tables {
    declared[table.name] = table
  }
  let seen : Map[String, Bool] = Map([])
  for change in delta.tables {
    guard declared.get(change.table) is Some(table) else {
      raise Invalid("unknown delta table")
    }
    require(!seen.contains(table.name), "duplicate delta table")
    seen[table.name] = true
    require(!change.rows.is_empty(), "delta table contains no changes")
    apply_delta_rows(table, indexed[table.name], change.rows, reverse)
  }
  let result = canonical_dataset(destination, indexed)
  verify_branch(destination, result)
  (destination, result)
}
