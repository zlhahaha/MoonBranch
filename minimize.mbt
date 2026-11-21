///|
#derive(FromJson, ToJson)
pub(all) struct ReductionGoal {
  version : Int32
  contract : DataContract
  preserve : Array[String]
  max_trials : Int32
}

///|
#derive(ToJson)
pub(all) struct ReductionResult {
  spec : Spec
  data : Dataset
  initial_roots : Int32
  remaining_roots : Int32
  initial_rows : Int32
  remaining_rows : Int32
  trials : Int32
  exhausted : Bool
}

///|
pub extend ReductionGoal with @json.FromJson::{from_json}

///|
pub extend ReductionGoal with @json.ToJson::{to_json}

///|
pub extend ReductionResult with @json.ToJson::{to_json}

///|
priv struct RootEntry {
  table : String
  key : Array[Json]
}

///|
fn flatten_roots(spec : Spec) -> Array[RootEntry] {
  let seen : Map[(String, String), Bool] = Map([])
  let entries : Array[RootEntry] = []
  for root in spec.roots {
    for key in root.keys {
      let id = (root.table, Json::array(key).stringify())
      if !seen.contains(id) {
        seen[id] = true
        entries.push({ table: root.table, key, })
      }
    }
  }
  entries
}

///|
fn group_roots(entries : Array[RootEntry]) -> Array[Root] {
  let keys : Map[String, Array[Array[Json]]] = Map([])
  for entry in entries {
    if keys.get(entry.table) is Some(items) {
      items.push(entry.key)
    } else {
      keys[entry.table] = [entry.key]
    }
  }
  let output : Array[Root] = []
  for table, values in keys {
    output.push({ table, keys: values, })
  }
  output
}

///|
fn requested_outcomes(
  original : ContractResult,
  preserve : Array[String],
) -> Map[String, Bool] raise BranchError {
  let indexed : Map[String, Bool] = Map([])
  let result : Map[String, Bool] = Map([])
  for check in original.checks {
    indexed[check.id] = check.passed
  }
  require(
    !preserve.is_empty(),
    "reduction needs at least one contract rule to preserve",
  )
  for id in preserve {
    require(!result.contains(id), "duplicate reduction witness: \{id}")
    guard indexed.get(id) is Some(expected) else {
      raise Invalid("unknown reduction witness: \{id}")
    }
    result[id] = expected
  }
  result
}

///|
fn same_witness(result : ContractResult, expected : Map[String, Bool]) -> Bool {
  for check in result.checks {
    if expected.get(check.id) is Some(value) && check.passed != value {
      return false
    }
  }
  true
}

///|
fn count_dataset(data : Dataset) -> Int32 {
  let mut count = 0
  for _, rows in data.tables {
    count += rows.length()
  }
  count
}

///|
fn remove_interval(
  entries : Array[RootEntry],
  start : Int32,
  end : Int32,
) -> Array[RootEntry] {
  let remainder : Array[RootEntry] = []
  for i, entry in entries {
    if i < start || i >= end {
      remainder.push(entry)
    }
  }
  remainder
}

///|
/// Shrink a known case while keeping the nominated assertions in the same
/// pass/fail state. This is bounded hierarchical reduction, not a guarantee
/// of a globally smallest fixture; it never fetches data from PostgreSQL.
pub fn reduce_fixture(
  recipe : Spec,
  data : Dataset,
  goal : ReductionGoal,
) -> ReductionResult raise BranchError {
  require(goal.version == 1, "unsupported reduction goal version")
  require(
    goal.max_trials > 0 && goal.max_trials <= 10000,
    "reduction requires a trial limit of 1 to 10000",
  )
  let outcomes = check_contract(recipe, data, goal.contract)
  let wanted = requested_outcomes(outcomes, goal.preserve)
  let original = flatten_roots(recipe)
  let mut selected = original
  let mut current_spec = recipe
  let mut current_data = data
  let mut trials = 0
  let mut granularity = 2
  while selected.length() > 1 && trials < goal.max_trials {
    let len = selected.length()
    let width = (len - 1) / granularity + 1
    let mut pos = 0
    let mut reduced = false
    while pos < len && trials < goal.max_trials {
      let kept = remove_interval(selected, pos, pos + width)
      pos += width
      if kept.is_empty() {
        continue
      }
      trials += 1
      let candidate_spec = { ..recipe, roots: group_roots(kept), }
      let candidate = slice(candidate_spec, data)
      let result = check_contract(candidate_spec, candidate, goal.contract)
      if same_witness(result, wanted) {
        selected = kept
        current_spec = candidate_spec
        current_data = candidate
        reduced = true
        if granularity > 2 {
          granularity -= 1
        }
        break
      }
    }
    if !reduced {
      if granularity >= len {
        break
      }
      granularity = if granularity >= len / 2 { len } else { granularity * 2 }
    }
  }
  {
    spec: current_spec,
    data: current_data,
    initial_roots: original.length(),
    remaining_roots: selected.length(),
    initial_rows: count_dataset(data),
    remaining_rows: count_dataset(current_data),
    trials,
    exhausted: trials >= goal.max_trials && selected.length() > 1,
  }
}
