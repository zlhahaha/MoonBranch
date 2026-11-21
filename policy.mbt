///|
#derive(FromJson, ToJson)
pub(all) struct DataPolicy {
  version : Int32
  require_classification : Bool
  allow_root_identifiers : Bool
  tables : Array[PolicyTable]
}

///|
#derive(FromJson, ToJson)
pub(all) struct PolicyTable {
  name : String
  columns : Array[ColumnPolicy]
  max_rows : Int32?
}

///|
#derive(FromJson, ToJson)
pub(all) struct ColumnPolicy {
  name : String
  handling : String
  reason : String
}

///|
#derive(ToJson)
pub(all) struct PolicyReport {
  allowed : Bool
  findings : Array[Finding]
}

///|
pub extend DataPolicy with @json.FromJson::{from_json}

///|
pub extend DataPolicy with @json.ToJson::{to_json}

///|
pub extend PolicyTable with @json.FromJson::{from_json}

///|
pub extend PolicyTable with @json.ToJson::{to_json}

///|
pub extend ColumnPolicy with @json.FromJson::{from_json}

///|
pub extend ColumnPolicy with @json.ToJson::{to_json}

///|
pub extend PolicyReport with @json.ToJson::{to_json}

///|
fn policy_index(
  policy : DataPolicy,
) -> Map[String, PolicyTable] raise BranchError {
  require(policy.version == 1, "unsupported policy version")
  let indexed : Map[String, PolicyTable] = Map([])
  for table in policy.tables {
    require(valid_name(table.name), "invalid policy table identifier")
    require(
      !indexed.contains(table.name),
      "duplicate policy table: \{table.name}",
    )
    indexed[table.name] = table
    if table.max_rows is Some(n) {
      require(n >= 0, "negative policy row limit: \{table.name}")
    }
    let names : Map[String, Bool] = Map([])
    for col in table.columns {
      require(valid_name(col.name), "invalid policy column identifier")
      require(
        !names.contains(col.name),
        "duplicate column policy: \{table.name}.\{col.name}",
      )
      names[col.name] = true
      require(
        !col.reason.trim().is_empty(),
        "classification reason required: \{table.name}.\{col.name}",
      )
      require(
        ["allow", "deny", "replace", "null"].contains(col.handling),
        "unsupported column handling: \{table.name}.\{col.name}",
      )
    }
  }
  indexed
}

///|
fn classify(
  spec : Spec,
  table : Table,
  column : String,
  policy : ColumnPolicy,
  findings : Array[Finding],
) -> Unit {
  let found = mask_value(spec, table.name, column)
  let failure = match policy.handling {
    "deny" => Some(("denied-column", "column must not be exported"))
    "replace" if !(found is Some(String(_))) =>
      Some(
        ("replacement-required", "explicit non-null replacement is required"),
      )
    "null" if !(found is Some(Null)) =>
      Some(("null-required", "explicit null replacement is required"))
    _ => None
  }
  if failure is Some((code, message)) {
    issue(findings, "error", code, table.name, message, column~)
  }
}

///|
/// Check declared export scope without reading any database rows or secrets.
pub fn evaluate_policy(
  spec : Spec,
  policy : DataPolicy,
) -> PolicyReport raise BranchError {
  validate(spec)
  let indexed = policy_index(policy)
  let findings : Array[Finding] = []
  if !policy.allow_root_identifiers {
    issue(
      findings, "error", "root-identifiers", "", "the artifact embeds root key values and its row identities",
    )
  }
  for table in spec.tables {
    guard indexed.get(table.name) is Some(entry) else {
      if policy.require_classification {
        issue(
          findings,
          "error",
          "unclassified-table",
          table.name,
          "no approved classification for table",
        )
      }
      continue
    }
    let by_column : Map[String, ColumnPolicy] = Map([])
    for col in entry.columns {
      by_column[col.name] = col
    }
    for name in table.columns {
      match by_column.get(name) {
        Some(rule) => classify(spec, table, name, rule, findings)
        None =>
          if policy.require_classification {
            issue(
              findings,
              "error",
              "unclassified-column",
              table.name,
              "column requires explicit classification",
              column=name,
            )
          }
      }
    }
  }
  { allowed: findings.is_empty(), findings, }
}

///|
/// Check both scope and the actual counts; the declared global budget alone
/// cannot establish a per-table export limit.
pub fn audit_branch(
  spec : Spec,
  data : Dataset,
  policy : DataPolicy,
) -> PolicyReport raise BranchError {
  verify_branch(spec, data)
  let declared = evaluate_policy(spec, policy)
  let limits = policy_index(policy)
  let findings = declared.findings.copy()
  for table in spec.tables {
    if limits.get(table.name) is Some(entry) && entry.max_rows is Some(limit) {
      let actual = data.tables[table.name].length()
      if actual > limit {
        issue(
          findings,
          "error",
          "table-row-limit",
          table.name,
          "branch contains \{actual} rows; policy allows \{limit}",
        )
      }
    }
  }
  { allowed: findings.is_empty(), findings, }
}
