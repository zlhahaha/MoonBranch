///|
#derive(FromJson, ToJson)
pub(all) struct DifferenceBudget {
  version : Int32
  allow_scope_change : Bool
  tables : Array[TableBudget]
}

///|
#derive(FromJson, ToJson)
pub(all) struct TableBudget {
  table : String
  max_added : Int32
  max_removed : Int32
  max_modified : Int32
  allowed_columns : Array[String]
  column_budgets : Array[ColumnBudget]
}

///|
#derive(FromJson, ToJson)
pub(all) struct ColumnBudget {
  column : String
  max_changed : Int32
}

///|
#derive(ToJson)
pub(all) struct BaselineResult {
  passed : Bool
  comparison : BranchComparison
  findings : Array[Finding]
}

///|
pub extend DifferenceBudget with @json.FromJson::{from_json}

///|
pub extend DifferenceBudget with @json.ToJson::{to_json}

///|
pub extend TableBudget with @json.FromJson::{from_json}

///|
pub extend TableBudget with @json.ToJson::{to_json}

///|
pub extend ColumnBudget with @json.FromJson::{from_json}

///|
pub extend ColumnBudget with @json.ToJson::{to_json}

///|
pub extend BaselineResult with @json.ToJson::{to_json}

///|
fn index_table_budget(
  spec : Spec,
  budget : DifferenceBudget,
) -> Map[String, TableBudget] raise BranchError {
  require(budget.version == 1, "unsupported difference budget version")
  let indexed : Map[String, TableBudget] = Map([])
  let tables : Map[String, Table] = Map([])
  for table in spec.tables {
    tables[table.name] = table
  }
  for item in budget.tables {
    guard tables.get(item.table) is Some(table) else {
      raise Invalid("budget references an unknown table: \{item.table}")
    }
    require(
      !indexed.contains(item.table),
      "duplicate difference budget: \{item.table}",
    )
    require(
      item.max_added >= 0 && item.max_removed >= 0 && item.max_modified >= 0,
      "difference limits cannot be negative",
    )
    require(
      item.allowed_columns.is_empty() ||
      names_in(item.allowed_columns, table.columns),
      "budget columns must be distinct and selected: \{item.table}",
    )
    let seen : Map[String, Bool] = Map([])
    for col in item.column_budgets {
      require(
        item.allowed_columns.contains(col.column),
        "column budget requires an allowed column: \{col.column}",
      )
      require(
        !seen.contains(col.column),
        "duplicate column budget: \{col.column}",
      )
      require(col.max_changed >= 0, "column budget must be non-negative")
      seen[col.column] = true
    }
    indexed[item.table] = item
  }
  indexed
}

///|
fn over_budget(
  change : TableChange,
  budget : TableBudget,
  issues : Array[Finding],
) -> Unit {
  for
    (kind, measured, limit) in [
      ("added", change.added, budget.max_added),
      ("removed", change.removed, budget.max_removed),
      ("modified", change.modified, budget.max_modified),
    ] {
    if measured > limit {
      issue(
        issues,
        "error",
        "over-\{kind}",
        change.table,
        "\{measured} rows \{kind}; limit is \{limit}",
      )
    }
  }
  for col, count in change.columns {
    if !budget.allowed_columns.contains(col) {
      issue(
        issues,
        "error",
        "unexpected-column-change",
        change.table,
        "\{count} row values changed",
        column=col,
      )
    }
  }
  for col in budget.column_budgets {
    if change.columns.get(col.column) is Some(n) && n > col.max_changed {
      issue(
        issues,
        "error",
        "column-change-budget",
        change.table,
        "\{n} row values changed; limit is \{col.max_changed}",
        column=col.column,
      )
    }
  }
}

///|
pub fn enforce_baseline(
  old_spec : Spec,
  old_data : Dataset,
  new_spec : Spec,
  new_data : Dataset,
  budget : DifferenceBudget,
) -> BaselineResult raise BranchError {
  let comparison = compare_branches(old_spec, old_data, new_spec, new_data)
  let limits = index_table_budget(old_spec, budget)
  let findings : Array[Finding] = []
  if !budget.allow_scope_change {
    for difference in comparison.differences {
      if difference.level == "warning" {
        issue(
          findings,
          "error",
          difference.code,
          difference.table,
          difference.message,
        )
      }
    }
  }
  for change in comparison.tables {
    match limits.get(change.table) {
      Some(limit) => over_budget(change, limit, findings)
      None =>
        if change.added > 0 || change.modified > 0 || change.removed > 0 {
          issue(
            findings,
            "error",
            "unbudgeted-table-change",
            change.table,
            "table has changes but no budget",
          )
        }
    }
  }
  {
    passed: comparison.comparable && findings.is_empty(),
    comparison,
    findings,
  }
}
