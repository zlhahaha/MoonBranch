///|
#derive(FromJson, ToJson)
pub(all) struct RootGroup {
  name : String
  roots : Array[Root]
  max_rows : Int32
}

///|
#derive(ToJson)
pub(all) struct NamedBranch {
  name : String
  spec : Spec
  data : Dataset
}

///|
pub extend RootGroup with @json.FromJson::{from_json}

///|
pub extend RootGroup with @json.ToJson::{to_json}

///|
pub extend NamedBranch with @json.ToJson::{to_json}

///|
fn table_signature(
  table : Table,
) -> (Array[String], Array[String], Array[String]) {
  let columns = table.columns.copy()
  columns.sort()
  let edges = table.foreign_keys.map(fn(fk) { fk.to_json().stringify() })
  edges.sort()
  (columns, table.key, edges)
}

///|
fn relationship_selection(spec : Spec) -> Array[String] {
  let tables : Map[String, Table] = Map([])
  for table in spec.tables {
    tables[table.name] = table
  }
  let rules : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for edge in spec.follow {
    let fk = tables[edge.child].foreign_keys[edge.foreign_key]
    let key = Json::array([Json::string(edge.child), fk.to_json()]).stringify()
    if !seen.contains(key) {
      seen[key] = true
      rules.push(key)
    }
  }
  rules.sort()
  rules
}

///|
fn verify_compatible_graph(left : Spec, right : Spec) -> Unit raise BranchError {
  require(left.schema == right.schema, "branches cover different schemas")
  require(
    left.tables.length() == right.tables.length(),
    "branch table sets differ",
  )
  let index : Map[String, Table] = Map([])
  for table in right.tables {
    index[table.name] = table
  }
  for table in left.tables {
    guard index.get(table.name) is Some(found) else {
      raise Invalid("branch table sets differ")
    }
    require(
      table_signature(table) == table_signature(found),
      "branch table metadata differs: \{table.name}",
    )
    for col in table.columns {
      require(
        mask_value(left, table.name, col) == mask_value(right, table.name, col),
        "branches use different masks in \{table.name}.\{col}",
      )
    }
  }
  require(
    relationship_selection(left) == relationship_selection(right),
    "branch downward traversal rules differ",
  )
}

///|
fn gather_rows(
  current : Map[String, Map[String, Map[String, Json]]],
  added : Map[String, Map[String, Map[String, Json]]],
  recipe : Spec,
) -> Unit raise BranchError {
  for table in recipe.tables {
    let items = current[table.name]
    for key, row in added[table.name] {
      if items.get(key) is Some(previous) {
        require(
          previous == row,
          "cannot combine conflicting snapshots: \{table.name}",
        )
      } else {
        items[key] = row
      }
    }
  }
}

///|
/// Coalesce independently captured cases with the same scope rules. Refuse
/// overlapping rows that disagree rather than arbitrarily choosing a winner.
pub fn compose_branches(
  branches : Array[(Spec, Dataset)],
  max_rows : Int32,
) -> (Spec, Dataset) raise BranchError {
  require(!branches.is_empty(), "compose requires at least one branch")
  require(max_rows > 0, "compose requires a positive row budget")
  let (base, initial) = branches[0]
  verify_branch(base, initial)
  let combined = index_rows(base, initial)
  let roots = base.roots.copy()
  for i = 1; i < branches.length(); i = i + 1 {
    let (spec, data) = branches[i]
    verify_branch(spec, data)
    verify_compatible_graph(base, spec)
    gather_rows(combined, index_rows(spec, data), base)
    roots.append(spec.roots)
  }
  let spec = freeze_roots({ ..base, max_rows, }, roots)
  let normalized = canonical_dataset(spec, combined)
  verify_branch(spec, normalized)
  (spec, normalized)
}

///|
/// Derive multiple portable cases from one branch. Groups can only choose roots
/// already present in the supplied data. Only the chosen closure is emitted.
pub fn partition_branch(
  recipe : Spec,
  branch : Dataset,
  groups : Array[RootGroup],
) -> Array[NamedBranch] raise BranchError {
  verify_branch(recipe, branch)
  require(!groups.is_empty(), "partition has no groups")
  let seen : Map[String, Bool] = Map([])
  let cases : Array[NamedBranch] = []
  for group in groups {
    require(valid_name(group.name), "invalid case name")
    require(!seen.contains(group.name), "duplicate case name: \{group.name}")
    require(
      group.max_rows > 0 && group.max_rows <= recipe.max_rows,
      "case can only shrink the original row budget",
    )
    seen[group.name] = true
    let spec = freeze_roots(
      { ..recipe, max_rows: group.max_rows, },
      group.roots,
    )
    let data = slice(spec, branch)
    cases.push({ name: group.name, spec, data, })
  }
  cases
}
