///|
#derive(FromJson, ToJson)
pub(all) struct ProbeSuite {
  version : Int32
  cases : Array[Probe]
}

///|
#derive(FromJson, ToJson)
pub(all) struct Probe {
  name : String
  table : String
  filters : Array[RootPredicate]
  group_by : Array[String]
  measure : String
  column : String
  max_groups : Int32
}

///|
#derive(FromJson, ToJson)
pub(all) struct ProbeResult {
  name : String
  groups : Array[ProbeGroup]
  overflow : Bool
}

///|
#derive(FromJson, ToJson)
pub(all) struct ProbeGroup {
  key : Array[Json]
  value : Json
}

///|
#derive(ToJson)
pub(all) struct ProbeDifference {
  name : String
  status : String
  groups_added : Int32
  groups_removed : Int32
  values_changed : Int32
  groups_compared : Int32
}

///|
#derive(ToJson)
pub(all) struct ProbeComparison {
  passed : Bool
  cases : Array[ProbeDifference]
}

///|
pub extend ProbeSuite with @json.FromJson::{from_json}

///|
pub extend ProbeSuite with @json.ToJson::{to_json}

///|
pub extend Probe with @json.FromJson::{from_json}

///|
pub extend Probe with @json.ToJson::{to_json}

///|
pub extend ProbeResult with @json.FromJson::{from_json}

///|
pub extend ProbeResult with @json.ToJson::{to_json}

///|
pub extend ProbeGroup with @json.FromJson::{from_json}

///|
pub extend ProbeGroup with @json.ToJson::{to_json}

///|
pub extend ProbeDifference with @json.ToJson::{to_json}

///|
pub extend ProbeComparison with @json.ToJson::{to_json}

///|
fn probe_measure(
  probe : Probe,
  table : Table,
  spec : Spec,
) -> String raise BranchError {
  if probe.measure == "count" {
    require(probe.column.is_empty(), "row count takes no measured column")
    return "count(*)::text"
  }
  require(
    table.columns.contains(probe.column),
    "probe can only measure a projected column",
  )
  require(
    mask_value(spec, table.name, probe.column) is None,
    "probe cannot measure masked data",
  )
  let col = "t.\{ident(probe.column)}"
  match probe.measure {
    "nonnull" => "count(\{col})::text"
    "distinct" => "count(DISTINCT \{col})::text"
    "sum" => "sum(\{col})::text"
    "min" => "min(\{col})::text"
    "max" => "max(\{col})::text"
    _ => raise Invalid("unsupported probe aggregation")
  }
}

///|
fn probe_sql(
  spec : Spec,
  table : Table,
  probe : Probe,
) -> String raise BranchError {
  require(
    probe.max_groups > 0 && probe.max_groups <= 10000,
    "probe group limit must be between 1 and 10000",
  )
  require(
    probe.group_by.length() <= 8 && probe.filters.length() <= 32,
    "probe is too complex",
  )
  require(
    probe.group_by.is_empty() || names_in(probe.group_by, table.columns),
    "probe group columns must be selected and unique",
  )
  let groups : Array[String] = []
  for col in probe.group_by {
    require(
      mask_value(spec, table.name, col) is None,
      "probe cannot group on masked data",
    )
    groups.push("t.\{ident(col)}")
  }
  let conditions : Array[String] = []
  for clause in probe.filters {
    require(
      mask_value(spec, table.name, clause.column) is None,
      "probe cannot filter on masked data",
    )
    conditions.push(predicate_sql(clause, table))
  }
  let group_keys = groups.map(fn(g) { "\{g}::text" }).join(", ")
  let group_clause = if groups.is_empty() {
    ""
  } else {
    "GROUP BY \{groups.join(", ")}"
  }
  let where_clause = if conditions.is_empty() {
    "TRUE"
  } else {
    conditions.join(" AND ")
  }
  let measure = probe_measure(probe, table, spec)
  let name = qualified(spec.schema, table.name)
  // Only complete group sets are comparable. If the cap is exceeded, no
  // values or arbitrary prefix of groups are emitted.
  let cap = probe.max_groups + 1
  "SELECT json_build_object('name', \{literal(probe.name)}, 'overflow', count(*) > \{probe.max_groups}, 'groups', CASE WHEN count(*) > \{probe.max_groups} THEN '[]'::json ELSE COALESCE(json_agg(s.* ORDER BY s.key::text COLLATE \"C\"), '[]'::json) END) FROM (SELECT json_build_array(\{group_keys}) AS key, \{measure} AS value FROM \{name} t WHERE \{where_clause} \{group_clause} LIMIT \{cap}) s"
}

///|
fn probe_statement(spec : Spec, suite : ProbeSuite) -> String raise BranchError {
  validate(spec)
  require(suite.version == 1, "unsupported suite version")
  require(
    !suite.cases.is_empty() && suite.cases.length() <= 64,
    "suite requires 1 to 64 probes",
  )
  let tables : Map[String, Table] = Map([])
  for table in spec.tables {
    tables[table.name] = table
  }
  let seen : Map[String, Bool] = Map([])
  let queries : Array[String] = []
  for i, probe in suite.cases {
    require(valid_name(probe.name), "invalid probe name")
    require(!seen.contains(probe.name), "duplicate probe name")
    seen[probe.name] = true
    guard tables.get(probe.table) is Some(table) else {
      raise Invalid("probe table is not selected")
    }
    queries.push(
      "SELECT \{i} AS pos, (\{probe_sql(spec, table, probe)}) AS report",
    )
  }
  "SELECT json_agg(report ORDER BY pos) FROM (\{queries.join(" UNION ALL ")}) q"
}

///|
pub fn probe_suite_sql(
  spec : Spec,
  suite : ProbeSuite,
) -> String raise BranchError {
  snapshot_sql(spec, "\{probe_statement(spec, suite)};")
}

///|
fn index_probe_groups(
  probe : ProbeResult,
) -> Map[String, Json] raise BranchError {
  let index : Map[String, Json] = Map([])
  require(
    !probe.overflow || probe.groups.is_empty(),
    "overflow report cannot contain groups",
  )
  for group in probe.groups {
    require(
      group.key.all(safe_input) && safe_input(group.value),
      "invalid probe result encoding",
    )
    let key = Json::array(group.key).stringify()
    require(!index.contains(key), "duplicate probe group")
    index[key] = group.value
  }
  index
}

///|
/// Compare aggregate outcomes from two disposable databases, withholding
/// actual group keys and measurements in the comparison report.
pub fn compare_probes(
  old : Array[ProbeResult],
  new : Array[ProbeResult],
) -> ProbeComparison raise BranchError {
  require(!old.is_empty() && old.length() == new.length(), "probe sets differ")
  let cases : Array[ProbeDifference] = []
  let names : Map[String, Bool] = Map([])
  for i, before in old {
    let after = new[i]
    require(
      valid_name(before.name) &&
      before.name == after.name &&
      !names.contains(before.name),
      "probe names or order differ",
    )
    names[before.name] = true
    let left = index_probe_groups(before)
    let right = index_probe_groups(after)
    let mut added = 0
    let mut removed = 0
    let mut changed = 0
    let mut compared = 0
    let status = if before.overflow || after.overflow {
      "overflow"
    } else {
      for group, value in left {
        if right.get(group) is Some(next) {
          compared += 1
          if value != next {
            changed += 1
          }
        } else {
          removed += 1
        }
      }
      for group, _ in right {
        if !left.contains(group) {
          added += 1
        }
      }
      if added + removed + changed == 0 {
        "matched"
      } else {
        "different"
      }
    }
    cases.push({
      name: before.name,
      status,
      groups_added: added,
      groups_removed: removed,
      values_changed: changed,
      groups_compared: compared,
    })
  }
  { passed: cases.all(fn(result) { result.status == "matched" }), cases, }
}
