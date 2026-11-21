///|
#derive(ToJson)
pub(all) struct Finding {
  level : String
  code : String
  table : String
  column : String
  message : String
}

///|
#derive(ToJson)
pub(all) struct PreflightReport {
  schema : String
  mode : String
  compatible : Bool
  findings : Array[Finding]
}

///|
pub extend Finding with @json.ToJson::{to_json}

///|
pub extend PreflightReport with @json.ToJson::{to_json}

///|
fn issue(
  findings : Array[Finding],
  level : String,
  code : String,
  table : String,
  message : String,
  column~ : String = "",
) -> Unit {
  findings.push({ level, code, table, column, message, })
}

///|
fn prefix_matches(index : CatalogIndex, cols : Array[String]) -> Bool {
  if !index.usable || index.columns.length() < cols.length() {
    return false
  }
  for i, col in cols {
    if index.columns[i] != col {
      return false
    }
  }
  true
}

///|
fn preflight_columns(
  table : Table,
  actual : CatalogTable,
  spec : Spec,
  findings : Array[Finding],
  target : Bool,
) -> Unit raise BranchError {
  let index = columns_index(actual)
  let keys = table.key.copy()
  for fk in table.foreign_keys {
    keys.append(fk.columns)
  }
  for col in table.columns {
    match index.get(col) {
      None =>
        issue(
          findings,
          "error",
          "column-missing",
          table.name,
          "column is absent",
          column=col,
        )
      Some(meta) => {
        if meta.generated || meta.identity {
          issue(
            findings,
            "error",
            "column-generated",
            table.name,
            "generated or identity column is selected",
            column=col,
          )
        }
        if keys.contains(col) && !meta.supported_key {
          issue(
            findings,
            "error",
            "key-type",
            table.name,
            "unsupported key type or collation",
            column=col,
          )
        }
        if target &&
          !meta.nullable &&
          mask_value(spec, table.name, col) is Some(Null) {
          issue(
            findings,
            "error",
            "mask-null",
            table.name,
            "null mask conflicts with NOT NULL",
            column=col,
          )
        }
      }
    }
  }
  if target {
    for meta in actual.columns {
      if !table.columns.contains(meta.name) &&
        !meta.nullable &&
        !meta.has_default &&
        !meta.generated &&
        !meta.identity {
        issue(
          findings,
          "error",
          "required-column-omitted",
          table.name,
          "target column needs a value, but the recipe omits it",
          column=meta.name,
        )
      }
    }
  }
}

///|
fn corresponds(
  declared : ForeignKey,
  actual : CatalogForeignKey,
  schema : String,
) -> Bool {
  declared.columns == actual.columns &&
  declared.parent == actual.parent_table &&
  actual.parent_schema == schema &&
  declared.references == actual.references
}

///|
fn preflight_relations(
  spec : Spec,
  table : Table,
  actual : CatalogTable,
  findings : Array[Finding],
  target : Bool,
) -> Unit {
  if table.key != actual.primary_key {
    issue(
      findings,
      "error",
      "primary-key-drift",
      table.name,
      "database primary key differs from recipe",
    )
  }
  for fk in actual.foreign_keys {
    if !table.foreign_keys.any(fn(declared) {
        corresponds(declared, fk, spec.schema)
      }) {
      issue(
        findings,
        "error",
        "undeclared-foreign-key",
        table.name,
        "database foreign key is absent from recipe: \{fk.name}",
      )
    } else if !fk.validated || !fk.match_simple {
      issue(
        findings,
        "error",
        "foreign-key-mode",
        table.name,
        "foreign key is unvalidated or not MATCH SIMPLE: \{fk.name}",
      )
    }
  }
  for fk in table.foreign_keys {
    let matches = actual.foreign_keys.filter(fn(candidate) {
      corresponds(fk, candidate, spec.schema)
    })
    if matches.is_empty() {
      issue(
        findings,
        "error",
        "missing-foreign-key",
        table.name,
        "declared relationship to \{fk.parent} is absent",
      )
    } else if matches.length() > 1 {
      issue(
        findings,
        "error",
        "duplicate-foreign-key",
        table.name,
        "database defines the same relationship more than once",
      )
    }
  }
  if !target {
    for edge in spec.follow {
      if edge.child == table.name {
        let fk = table.foreign_keys[edge.foreign_key]
        if !actual.indexes.any(fn(index) { prefix_matches(index, fk.columns) }) {
          issue(
            findings,
            "warning",
            "follow-index",
            table.name,
            "consider a btree index beginning with \{fk.columns.join(", ")}",
          )
        }
      }
    }
  }
}

///|
/// Check what is knowable from catalog metadata alone. Runtime constraints,
/// permission checks and application correctness still need a rehearsal.
pub fn preflight(
  spec : Spec,
  catalog : Catalog,
  target~ : Bool = false,
) -> PreflightReport raise BranchError {
  validate(spec)
  let index = catalog_index(catalog)
  let findings : Array[Finding] = []
  if spec.schema != catalog.schema {
    issue(
      findings, "error", "schema-mismatch", "", "recipe and catalog name different schemas",
    )
  }
  for table in spec.tables {
    guard index.get(table.name) is Some(actual) else {
      issue(findings, "error", "table-missing", table.name, "table is absent")
      continue
    }
    if !actual.eligible {
      issue(
        findings,
        "error",
        "table-unsupported",
        table.name,
        "table kind or row policy falls outside capture scope",
      )
    }
    if target && actual.has_triggers {
      issue(
        findings,
        "error",
        "enabled-trigger",
        table.name,
        "target has an enabled user trigger",
      )
    }
    preflight_columns(table, actual, spec, findings, target)
    preflight_relations(spec, table, actual, findings, target)
  }
  {
    schema: catalog.schema,
    mode: if target {
      "target"
    } else {
      "source"
    },
    compatible: !findings.any(fn(f) { f.level == "error" }),
    findings,
  }
}
