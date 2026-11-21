///|
#derive(FromJson, ToJson)
pub(all) struct FixtureEdit {
  version : Int32
  edits : Array[RecordEdit]
}

///|
#derive(FromJson, ToJson)
pub(all) struct RecordEdit {
  action : String
  table : String
  key : Array[Json]
  expected : Map[String, Json]
  values : Map[String, Json]
}

///|
pub extend FixtureEdit with @json.FromJson::{from_json}

///|
pub extend FixtureEdit with @json.ToJson::{to_json}

///|
pub extend RecordEdit with @json.FromJson::{from_json}

///|
pub extend RecordEdit with @json.ToJson::{to_json}

///|
fn edit_values(
  table : Table,
  values : Map[String, Json],
) -> Unit raise BranchError {
  for column, value in values {
    require(
      table.columns.contains(column),
      "edit references a column outside the recipe",
    )
    require(safe_input(value), "edit values must be PostgreSQL text or null")
  }
}

///|
fn match_expected(
  current : Map[String, Json],
  expected : Map[String, Json],
  name : String,
) -> Unit raise BranchError {
  for col, val in expected {
    require(
      current.get(col) == Some(val),
      "fixture edit precondition failed in \{name}.\{col}",
    )
  }
}

///|
fn check_edit_mask(
  spec : Spec,
  table : Table,
  row : Map[String, Json],
) -> Unit raise BranchError {
  for col in table.columns {
    if mask_value(spec, table.name, col) is Some(mask) {
      require(
        row[col] == mask,
        "edit violates the branch mask in \{table.name}.\{col}",
      )
    }
  }
}

///|
fn run_edit(
  spec : Spec,
  table : Table,
  action : RecordEdit,
  rows : Map[String, Map[String, Json]],
) -> Unit raise BranchError {
  let key = Json::array(action.key).stringify()
  edit_values(table, action.expected)
  edit_values(table, action.values)
  match action.action {
    "insert" => {
      require(action.expected.is_empty(), "insert precondition is absence")
      require(!rows.contains(key), "fixture insert key already exists")
      validate_delta_row(table, action.values, key)
      check_edit_mask(spec, table, action.values)
      rows[key] = action.values
    }
    "update" => {
      guard rows.get(key) is Some(current) else {
        raise Invalid("fixture update row is absent")
      }
      require(
        !action.values.is_empty() && !action.expected.is_empty(),
        "update requires values and an explicit precondition",
      )
      match_expected(current, action.expected, table.name)
      let updated = current.copy()
      for col, val in action.values {
        require(
          !table.key.contains(col),
          "fixture edit cannot change a primary key",
        )
        require(
          action.expected.contains(col),
          "update requires the previous value for every edited column",
        )
        updated[col] = val
      }
      check_edit_mask(spec, table, updated)
      rows[key] = updated
    }
    "delete" => {
      require(
        action.values.is_empty(),
        "delete cannot carry replacement values",
      )
      require(
        action.expected.length() == table.columns.length(),
        "delete requires the complete previous row",
      )
      guard rows.get(key) is Some(current) else {
        raise Invalid("fixture delete row is absent")
      }
      match_expected(current, action.expected, table.name)
      rows.remove(key)
    }
    _ => raise Invalid("unsupported fixture edit action")
  }
}

///|
/// Apply explicit test-data edits without writing to PostgreSQL. A closed
/// result is required; disconnected insertions and partial deletes fail.
pub fn edit_fixture(
  spec : Spec,
  fixture : Dataset,
  changes : FixtureEdit,
) -> Dataset raise BranchError {
  verify_branch(spec, fixture)
  require(changes.version == 1, "unsupported fixture edit version")
  require(!changes.edits.is_empty(), "fixture edit has no operations")
  let indexed = index_rows(spec, fixture)
  let tables : Map[String, Table] = Map([])
  let seen : Map[(String, String), Bool] = Map([])
  for table in spec.tables {
    tables[table.name] = table
  }
  for item in changes.edits {
    guard tables.get(item.table) is Some(table) else {
      raise Invalid("fixture edit references an undeclared table")
    }
    require(
      item.key.length() == table.key.length() &&
      item.key.all(fn(v) { v is String(_) && safe_input(v) }),
      "fixture edit key must match the table primary key",
    )
    let identity = (item.table, Json::array(item.key).stringify())
    require(!seen.contains(identity), "fixture edit repeats a row")
    seen[identity] = true
    run_edit(spec, table, item, indexed[table.name])
  }
  let normalized = canonical_dataset(spec, indexed)
  verify_branch(spec, normalized)
  normalized
}
