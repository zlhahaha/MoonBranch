///|
#derive(FromJson, ToJson)
pub(all) struct RelationshipContract {
  version : Int32
  rules : Array[RelationshipRule]
}

///|
#derive(FromJson, ToJson)
pub(all) struct RelationshipRule {
  id : String
  child : String
  foreign_key : Int32
  min_children : Int32
  max_children : Int32?
  root_parents_only : Bool
  child_matches : Array[ValueMatch]
  parent_matches : Array[ValueMatch]
}

///|
#derive(FromJson, ToJson)
pub(all) struct ValueMatch {
  column : String
  value : Json
}

///|
#derive(ToJson)
pub(all) struct RelationshipCheck {
  id : String
  passed : Bool
  parent_rows : Int32
  matched_children : Int32
  below_minimum : Int32
  above_maximum : Int32
}

///|
#derive(ToJson)
pub(all) struct RelationshipReport {
  passed : Bool
  checks : Array[RelationshipCheck]
}

///|
pub extend RelationshipContract with @json.FromJson::{from_json}

///|
pub extend RelationshipContract with @json.ToJson::{to_json}

///|
pub extend RelationshipRule with @json.FromJson::{from_json}

///|
pub extend RelationshipRule with @json.ToJson::{to_json}

///|
pub extend ValueMatch with @json.FromJson::{from_json}

///|
pub extend ValueMatch with @json.ToJson::{to_json}

///|
pub extend RelationshipCheck with @json.ToJson::{to_json}

///|
pub extend RelationshipReport with @json.ToJson::{to_json}

///|
fn validate_matches(
  matches : Array[ValueMatch],
  table : Table,
) -> Unit raise BranchError {
  let seen : Map[String, Bool] = Map([])
  for clause in matches {
    require(
      table.columns.contains(clause.column),
      "test filter uses a column outside recipe",
    )
    require(!seen.contains(clause.column), "a test filter repeats a column")
    require(safe_input(clause.value), "test filter values must be text or null")
    seen[clause.column] = true
  }
}

///|
fn matches_values(row : Map[String, Json], filters : Array[ValueMatch]) -> Bool {
  filters.all(fn(filter) { row.get(filter.column) == Some(filter.value) })
}

///|
fn check_relationship(
  recipe : Spec,
  data : Dataset,
  rule : RelationshipRule,
  child : Table,
  parent : Table,
) -> RelationshipCheck raise BranchError {
  require(rule.min_children >= 0, "invalid child minimum")
  if rule.max_children is Some(maximum) {
    require(maximum >= rule.min_children, "invalid child maximum")
  }
  validate_matches(rule.child_matches, child)
  validate_matches(rule.parent_matches, parent)
  let roots : Map[String, Bool] = Map([])
  if rule.root_parents_only {
    for root in recipe.roots {
      if root.table == parent.name {
        for key in root.keys {
          roots[Json::array(key).stringify()] = true
        }
      }
    }
  }
  let counts : Map[String, Int32] = Map([])
  for row in data.tables[parent.name] {
    if row_key(row, parent.key) is Some(id) &&
      matches_values(row, rule.parent_matches) &&
      (!rule.root_parents_only || roots.contains(id)) {
      counts[id] = 0
    }
  }
  let fk = child.foreign_keys[rule.foreign_key]
  let mut matched_children = 0
  for row in data.tables[child.name] {
    if row_key(row, fk.columns) is Some(key) &&
      counts.get(key) is Some(count) &&
      matches_values(row, rule.child_matches) {
      counts[key] = count + 1
      matched_children += 1
    }
  }
  let mut below_minimum = 0
  let mut above_maximum = 0
  for _, count in counts {
    if count < rule.min_children {
      below_minimum += 1
    }
    if rule.max_children is Some(maximum) && count > maximum {
      above_maximum += 1
    }
  }
  {
    id: rule.id,
    passed: !counts.is_empty() && below_minimum == 0 && above_maximum == 0,
    parent_rows: counts.length(),
    matched_children,
    below_minimum,
    above_maximum,
  }
}

///|
/// Check per-parent business assertions, which global row counts cannot
/// express. Empty parent populations fail instead of passing vacuously.
pub fn check_relationships(
  spec : Spec,
  data : Dataset,
  contract : RelationshipContract,
) -> RelationshipReport raise BranchError {
  verify_branch(spec, data)
  require(contract.version == 1, "unsupported relationship contract version")
  require(!contract.rules.is_empty(), "relationship contract has no rules")
  let tables : Map[String, Table] = Map([])
  let ids : Map[String, Bool] = Map([])
  for table in spec.tables {
    tables[table.name] = table
  }
  let checks : Array[RelationshipCheck] = []
  for rule in contract.rules {
    require(
      valid_name(rule.id) && !ids.contains(rule.id),
      "invalid or duplicate relationship rule ID",
    )
    ids[rule.id] = true
    guard tables.get(rule.child) is Some(child) else {
      raise Invalid("relationship child table is not selected")
    }
    require(
      rule.foreign_key >= 0 && rule.foreign_key < child.foreign_keys.length(),
      "relationship foreign key index outside recipe",
    )
    let parent = tables[child.foreign_keys[rule.foreign_key].parent]
    checks.push(check_relationship(spec, data, rule, child, parent))
  }
  { passed: checks.all(fn(check) { check.passed }), checks, }
}
