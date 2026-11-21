///|
#derive(FromJson, ToJson)
pub(all) struct DataContract {
  version : Int32
  rules : Array[Rule]
}

///|
#derive(FromJson, ToJson)
pub(all) struct Rule {
  id : String
  table : String
  kind : String
  columns : Array[String]
  values : Array[Json]
  min : Int32?
  max : Int32?
}

///|
#derive(ToJson)
pub(all) struct CheckResult {
  id : String
  table : String
  passed : Bool
  observed : Int32
  message : String
}

///|
#derive(ToJson)
pub(all) struct ContractResult {
  passed : Bool
  checks : Array[CheckResult]
}

///|
pub extend DataContract with @json.FromJson::{from_json}

///|
pub extend DataContract with @json.ToJson::{to_json}

///|
pub extend Rule with @json.FromJson::{from_json}

///|
pub extend Rule with @json.ToJson::{to_json}

///|
pub extend CheckResult with @json.ToJson::{to_json}

///|
pub extend ContractResult with @json.ToJson::{to_json}

///|
fn validate_bounds(rule : Rule, required : Bool) -> Unit raise BranchError {
  if required {
    require(
      rule.min is Some(_) || rule.max is Some(_),
      "rule needs a min or max: \{rule.id}",
    )
    if rule.min is Some(min) {
      require(min >= 0, "negative rule minimum: \{rule.id}")
    }
    if rule.max is Some(max) {
      require(max >= 0, "negative rule maximum: \{rule.id}")
      if rule.min is Some(min) {
        require(min <= max, "rule range is reversed: \{rule.id}")
      }
    }
  } else {
    require(
      rule.min is None && rule.max is None,
      "unexpected min or max: \{rule.id}",
    )
  }
}

///|
fn validate_rule(rule : Rule, table : Table) -> Unit raise BranchError {
  let empty_cols = rule.columns.is_empty()
  let empty_values = rule.values.is_empty()
  if !empty_cols {
    require(
      names_in(rule.columns, table.columns),
      "rule columns must be distinct and selected: \{rule.id}",
    )
  }
  require(
    rule.values.all(safe_input),
    "rule accepts only text or null values: \{rule.id}",
  )
  match rule.kind {
    "rows" => {
      require(
        empty_cols && empty_values,
        "rows rule has no columns or values: \{rule.id}",
      )
      validate_bounds(rule, true)
    }
    "distinct" => {
      require(
        !empty_cols && empty_values,
        "distinct rule needs columns only: \{rule.id}",
      )
      validate_bounds(rule, true)
    }
    "matching" => {
      require(
        !empty_cols && rule.columns.length() == rule.values.length(),
        "matching rule requires one value per column: \{rule.id}",
      )
      validate_bounds(rule, true)
    }
    "not-null" | "unique" => {
      require(
        !empty_cols && empty_values,
        "rule needs columns only: \{rule.id}",
      )
      validate_bounds(rule, false)
    }
    "allowed" => {
      require(
        rule.columns.length() == 1 && !empty_values,
        "allowed rule needs one column and allowed values: \{rule.id}",
      )
      validate_bounds(rule, false)
    }
    _ => raise Invalid("unsupported rule kind: \{rule.id}")
  }
}

///|
fn within_bounds(rule : Rule, n : Int32) -> Bool {
  n >= rule.min.unwrap_or(0) && n <= rule.max.unwrap_or(n)
}

///|
fn tuple_frequencies(
  rows : Array[Map[String, Json]],
  fields : Array[String],
) -> Map[String, Int32] {
  let freq : Map[String, Int32] = Map([])
  for row in rows {
    let key = Json::array(fields.map(fn(col) { row[col] })).stringify()
    freq[key] = freq.get(key).unwrap_or(0) + 1
  }
  freq
}

///|
fn evaluate_rule(
  rule : Rule,
  rows : Array[Map[String, Json]],
) -> (Int32, Bool, String) {
  match rule.kind {
    "rows" => {
      let count = rows.length()
      (count, within_bounds(rule, count), "total row count")
    }
    "distinct" => {
      let count = tuple_frequencies(rows, rule.columns).length()
      (count, within_bounds(rule, count), "distinct tuple count")
    }
    "matching" => {
      let mut count = 0
      for row in rows {
        let mut matches = true
        for i, column in rule.columns {
          if row[column] != rule.values[i] {
            matches = false
            break
          }
        }
        if matches {
          count += 1
        }
      }
      (count, within_bounds(rule, count), "matching row count")
    }
    "not-null" => {
      let mut count = 0
      for row in rows {
        if rule.columns.any(fn(col) { row[col] is Null }) {
          count += 1
        }
      }
      (count, count == 0, "rows with a null in the tested columns")
    }
    "unique" => {
      let mut count = 0
      for _, n in tuple_frequencies(rows, rule.columns) {
        count += n - 1
      }
      (count, count == 0, "duplicate tuple rows, treating nulls as equal")
    }
    "allowed" => {
      let allowed : Map[String, Bool] = Map([])
      for value in rule.values {
        allowed[value.stringify()] = true
      }
      let mut count = 0
      for row in rows {
        if !allowed.contains(row[rule.columns[0]].stringify()) {
          count += 1
        }
      }
      (count, count == 0, "rows outside the allowlist")
    }
    _ => (0, false, "unsupported rule")
  }
}

///|
/// Evaluate CI assertions on a verified branch. Reports never echo row values.
pub fn check_contract(
  spec : Spec,
  data : Dataset,
  contract : DataContract,
) -> ContractResult raise BranchError {
  verify_branch(spec, data)
  require(contract.version == 1, "unsupported data contract version")
  require(
    !contract.rules.is_empty(),
    "data contract must have at least one rule",
  )
  let seen : Map[String, Bool] = Map([])
  let tables : Map[String, Table] = Map([])
  for table in spec.tables {
    tables[table.name] = table
  }
  let checks : Array[CheckResult] = []
  for rule in contract.rules {
    require(valid_name(rule.id), "rule IDs must be lowercase identifiers")
    require(!seen.contains(rule.id), "duplicate rule ID: \{rule.id}")
    seen[rule.id] = true
    guard tables.get(rule.table) is Some(table) else {
      raise Invalid("contract references an undeclared table: \{rule.table}")
    }
    validate_rule(rule, table)
    let (observed, passed, message) = evaluate_rule(
      rule,
      data.tables[table.name],
    )
    checks.push({ id: rule.id, table: table.name, observed, passed, message, })
  }
  { passed: checks.all(fn(check) { check.passed }), checks, }
}
