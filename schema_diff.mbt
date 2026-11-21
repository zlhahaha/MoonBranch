///|
#derive(ToJson)
pub(all) struct SchemaDifference {
  level : String
  code : String
  table : String
  field : String
  previous : String
  current : String
}

///|
#derive(ToJson)
pub(all) struct SchemaComparison {
  compatible : Bool
  changes : Array[SchemaDifference]
}

///|
pub extend SchemaDifference with @json.ToJson::{to_json}

///|
pub extend SchemaComparison with @json.ToJson::{to_json}

///|
fn schema_change(
  changes : Array[SchemaDifference],
  level : String,
  code : String,
  table : String,
  field : String,
  previous : String,
  current : String,
) -> Unit {
  changes.push({ level, code, table, field, previous, current, })
}

///|
fn describes(column : CatalogColumn) -> String {
  let nullable = if column.nullable { "NULL" } else { "NOT NULL" }
  "\{column.type_name} \{nullable}"
}

///|
fn is_builtin_widening(before : String, after : String) -> Bool {
  match (before, after) {
    ("smallint", "integer" | "bigint") | ("integer", "bigint") => true
    _ => false
  }
}

///|
fn compare_selected_column(
  table : Table,
  old : CatalogColumn,
  new : CatalogColumn,
  changes : Array[SchemaDifference],
) -> Unit {
  let name = table.name
  let col = old.name
  if old.type_name != new.type_name {
    let level = if guaranteed_widening(old.type_name, new.type_name) {
      "info"
    } else {
      "warning"
    }
    schema_change(
      changes,
      level,
      "column-type",
      name,
      col,
      old.type_name,
      new.type_name,
    )
  }
  if old.nullable != new.nullable {
    schema_change(
      changes,
      if new.nullable {
        "info"
      } else {
        "warning"
      },
      "nullability",
      name,
      col,
      old.nullable.to_string(),
      new.nullable.to_string(),
    )
  }
  if old.has_default != new.has_default {
    schema_change(
      changes,
      "info",
      "default-presence",
      name,
      col,
      old.has_default.to_string(),
      new.has_default.to_string(),
    )
  }
  if old.generated != new.generated {
    schema_change(
      changes,
      if new.generated {
        "error"
      } else {
        "info"
      },
      "generated",
      name,
      col,
      old.generated.to_string(),
      new.generated.to_string(),
    )
  }
  if old.identity != new.identity {
    schema_change(
      changes,
      if new.identity {
        "error"
      } else {
        "info"
      },
      "identity",
      name,
      col,
      old.identity.to_string(),
      new.identity.to_string(),
    )
  }
}

///|
fn compare_relation_metadata(
  name : String,
  old : CatalogTable,
  new : CatalogTable,
  changes : Array[SchemaDifference],
) -> Unit {
  if old.eligible != new.eligible {
    schema_change(
      changes,
      if new.eligible {
        "info"
      } else {
        "error"
      },
      "capture-eligibility",
      name,
      "",
      old.eligible.to_string(),
      new.eligible.to_string(),
    )
  }
  if old.has_triggers != new.has_triggers {
    schema_change(
      changes,
      if new.has_triggers {
        "error"
      } else {
        "info"
      },
      "user-triggers",
      name,
      "",
      old.has_triggers.to_string(),
      new.has_triggers.to_string(),
    )
  }
  for fk in old.foreign_keys {
    for candidate in new.foreign_keys {
      if fk.columns == candidate.columns &&
        fk.parent_schema == candidate.parent_schema &&
        fk.parent_table == candidate.parent_table &&
        fk.references == candidate.references &&
        fk.deferrable != candidate.deferrable {
        schema_change(
          changes,
          if candidate.deferrable {
            "info"
          } else {
            "warning"
          },
          "fk-deferrability",
          name,
          fk.name,
          fk.deferrable.to_string(),
          candidate.deferrable.to_string(),
        )
      }
    }
  }
}

///|
/// Compare only tables covered by the recipe. The candidate is also checked
/// with the target compatibility rules; data-dependent checks need replay.
pub fn compare_catalogs(
  spec : Spec,
  baseline : Catalog,
  candidate : Catalog,
) -> SchemaComparison raise BranchError {
  let verdict = preflight(spec, candidate, target=true)
  let before = catalog_index(baseline)
  let after = catalog_index(candidate)
  require(
    baseline.schema == spec.schema,
    "baseline catalog schema differs from recipe",
  )
  let changes : Array[SchemaDifference] = []
  for table in spec.tables {
    guard before.get(table.name) is Some(old) &&
      after.get(table.name) is Some(new) else {
      if after.contains(table.name) {
        schema_change(
          changes,
          "info",
          "table-added",
          table.name,
          "",
          "",
          "present",
        )
      }
      continue
    }
    compare_relation_metadata(table.name, old, new, changes)
    let old_columns = columns_index(old)
    let new_columns = columns_index(new)
    for col in table.columns {
      if old_columns.get(col) is Some(prev) &&
        new_columns.get(col) is Some(curr) {
        compare_selected_column(table, prev, curr, changes)
      } else if new_columns.get(col) is Some(curr) {
        schema_change(
          changes,
          "info",
          "selected-column-added",
          table.name,
          col,
          "",
          describes(curr),
        )
      }
    }
    for col in new.columns {
      if !table.columns.contains(col.name) && !old_columns.contains(col.name) {
        schema_change(
          changes,
          "info",
          "unselected-column-added",
          table.name,
          col.name,
          "",
          describes(col),
        )
      }
    }
    for col in old.columns {
      if !table.columns.contains(col.name) && !new_columns.contains(col.name) {
        schema_change(
          changes,
          "info",
          "unselected-column-removed",
          table.name,
          col.name,
          describes(col),
          "",
        )
      }
    }
  }
  for f in verdict.findings {
    schema_change(changes, f.level, f.code, f.table, f.column, "", f.message)
  }
  { compatible: verdict.compatible, changes, }
}
