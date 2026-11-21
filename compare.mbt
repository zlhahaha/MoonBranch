///|
#derive(ToJson)
pub(all) struct TableChange {
  table : String
  added : Int32
  removed : Int32
  modified : Int32
  unchanged : Int32
  columns : Map[String, Int32]
}

///|
#derive(ToJson)
pub(all) struct BranchComparison {
  comparable : Bool
  differences : Array[Finding]
  tables : Array[TableChange]
}

///|
pub extend TableChange with @json.ToJson::{to_json}

///|
pub extend BranchComparison with @json.ToJson::{to_json}

///|
fn recipe_diff(left : Spec, right : Spec) -> Array[Finding] {
  let findings : Array[Finding] = []
  if left.schema != right.schema {
    issue(findings, "error", "schema-changed", "", "branch schema changed")
  }
  let right_tables : Map[String, Table] = Map([])
  for table in right.tables {
    right_tables[table.name] = table
  }
  let names : Map[String, Bool] = Map([])
  for table in left.tables {
    names[table.name] = true
    match right_tables.get(table.name) {
      None =>
        issue(
          findings,
          "error",
          "table-removed",
          table.name,
          "table missing from candidate recipe",
        )
      Some(new) => {
        if table.key != new.key {
          issue(
            findings,
            "error",
            "key-changed",
            table.name,
            "row identities are not comparable",
          )
        }
        for col in table.columns {
          if !new.columns.contains(col) {
            issue(
              findings,
              "error",
              "column-removed",
              table.name,
              "column missing from candidate recipe",
              column=col,
            )
          }
        }
        for col in new.columns {
          if !table.columns.contains(col) {
            issue(
              findings,
              "error",
              "column-added",
              table.name,
              "candidate recipe projects a new column",
              column=col,
            )
          }
        }
        let signature = fn(fk : ForeignKey) { fk.to_json().stringify() }
        let old_edges = table.foreign_keys.map(signature)
        let new_edges = new.foreign_keys.map(signature)
        old_edges.sort()
        new_edges.sort()
        if old_edges != new_edges {
          issue(
            findings,
            "warning",
            "relationships-changed",
            table.name,
            "foreign key graph differs",
          )
        }
        for col in table.columns {
          if mask_value(left, table.name, col) !=
            mask_value(right, table.name, col) {
            issue(
              findings,
              "error",
              "mask-changed",
              table.name,
              "mask differs between branches",
              column=col,
            )
          }
        }
      }
    }
  }
  for table in right.tables {
    if !names.contains(table.name) {
      issue(
        findings,
        "error",
        "table-added",
        table.name,
        "candidate recipe includes a new table",
      )
    }
  }
  if @json.ToJson::to_json(left.roots) != @json.ToJson::to_json(right.roots) {
    issue(findings, "warning", "roots-changed", "", "root selections differ")
  }
  if @json.ToJson::to_json(left.follow) != @json.ToJson::to_json(right.follow) {
    issue(
      findings, "warning", "follow-changed", "", "explicit child selection differs",
    )
  }
  findings
}

///|
fn change_table(
  table : Table,
  old_rows : Array[Map[String, Json]],
  new_rows : Array[Map[String, Json]],
) -> TableChange {
  let by_key : Map[String, Map[String, Json]] = Map([])
  for row in old_rows {
    if row_key(row, table.key) is Some(key) {
      by_key[key] = row
    }
  }
  let mut added = 0
  let mut modified = 0
  let mut unchanged = 0
  let per_col : Map[String, Int32] = Map([])
  for row in new_rows {
    if row_key(row, table.key) is Some(key) && by_key.get(key) is Some(previous) {
      let mut changed = false
      for col in table.columns {
        if previous[col] != row[col] {
          per_col[col] = per_col.get(col).unwrap_or(0) + 1
          changed = true
        }
      }
      if changed {
        modified += 1
      } else {
        unchanged += 1
      }
    } else {
      added += 1
    }
  }
  let columns : Map[String, Int32] = Map([])
  for col in table.columns {
    if per_col.get(col) is Some(n) {
      columns[col] = n
    }
  }
  {
    table: table.name,
    added,
    removed: old_rows.length() - modified - unchanged,
    modified,
    unchanged,
    columns,
  }
}

///|
/// Compare branch rows by primary key and report counts, never row values.
pub fn compare_branches(
  old_spec : Spec,
  old_data : Dataset,
  new_spec : Spec,
  new_data : Dataset,
) -> BranchComparison raise BranchError {
  verify_branch(old_spec, old_data)
  verify_branch(new_spec, new_data)
  let differences = recipe_diff(old_spec, new_spec)
  let comparable = !differences.any(fn(f) { f.level == "error" })
  let tables = if comparable {
    old_spec.tables.map(fn(table) {
      change_table(
        table,
        old_data.tables[table.name],
        new_data.tables[table.name],
      )
    })
  } else {
    []
  }
  { comparable, differences, tables, }
}
