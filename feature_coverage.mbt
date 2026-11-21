///|
#derive(FromJson, ToJson)
pub(all) struct CoverageSpec {
  version : Int32
  requirements : Array[CoverageRequirement]
}

///|
#derive(FromJson, ToJson)
pub(all) struct CoverageRequirement {
  id : String
  table : String
  kind : String
  columns : Array[String]
  examples : Array[Array[Json]]
  minimum : Int32
  foreign_key : Int32?
}

///|
#derive(ToJson)
pub(all) struct CoverageMeasure {
  id : String
  kind : String
  observed : Int32
  required : Int32
  missing_examples : Array[Int32]
  covered : Bool
}

///|
#derive(ToJson)
pub(all) struct FixtureCoverage {
  covered : Bool
  measures : Array[CoverageMeasure]
}

///|
pub extend CoverageSpec with @json.FromJson::{from_json}

///|
pub extend CoverageSpec with @json.ToJson::{to_json}

///|
pub extend CoverageRequirement with @json.FromJson::{from_json}

///|
pub extend CoverageRequirement with @json.ToJson::{to_json}

///|
pub extend CoverageMeasure with @json.ToJson::{to_json}

///|
pub extend FixtureCoverage with @json.ToJson::{to_json}

///|
fn validate_coverage_requirement(
  requirement : CoverageRequirement,
  table : Table,
) -> Unit raise BranchError {
  require(valid_name(requirement.id), "invalid coverage requirement identifier")
  require(requirement.minimum > 0, "coverage minimum must be positive")
  let has_cols = !requirement.columns.is_empty()
  let has_examples = !requirement.examples.is_empty()
  if has_cols {
    require(
      names_in(requirement.columns, table.columns),
      "invalid or duplicate coverage column",
    )
  }
  match requirement.kind {
    "rows" | "roots" =>
      require(
        !has_cols && !has_examples && requirement.foreign_key is None,
        "row coverage has no columns, examples, or foreign key index",
      )
    "examples" => {
      require(
        has_cols && has_examples && requirement.foreign_key is None,
        "examples need columns and values",
      )
      require(
        requirement.minimum <= requirement.examples.length(),
        "example minimum exceeds the example set",
      )
      let seen : Map[String, Bool] = Map([])
      for tuple in requirement.examples {
        require(
          tuple.length() == requirement.columns.length() &&
          tuple.all(safe_input),
          "invalid coverage example",
        )
        let signature = Json::array(tuple).stringify()
        require(!seen.contains(signature), "duplicate coverage example")
        seen[signature] = true
      }
    }
    "linked" | "unlinked" | "fanout" => {
      require(
        !has_cols && !has_examples,
        "relationship coverage uses only the foreign key index",
      )
      guard requirement.foreign_key is Some(index) else {
        raise Invalid("missing coverage foreign key")
      }
      require(
        index >= 0 && index < table.foreign_keys.length(),
        "invalid coverage foreign key index",
      )
    }
    _ => raise Invalid("unsupported fixture coverage metric")
  }
}

///|
fn example_coverage(
  req : CoverageRequirement,
  rows : Array[Map[String, Json]],
) -> (Int32, Array[Int32]) {
  let tuples = tuple_frequencies(rows, req.columns)
  let missing : Array[Int32] = []
  for i, tuple in req.examples {
    if !tuples.contains(Json::array(tuple).stringify()) {
      missing.push(i)
    }
  }
  (req.examples.length() - missing.length(), missing)
}

///|
fn relationship_coverage(
  req : CoverageRequirement,
  table : Table,
  rows : Array[Map[String, Json]],
) -> Int32 {
  let index = req.foreign_key.unwrap_or(0)
  let fk = table.foreign_keys[index]
  let mut linked = 0
  let mut largest = 0
  let parents : Map[String, Int32] = Map([])
  for row in rows {
    if row_key(row, fk.columns) is Some(key) {
      linked += 1
      let count = parents.get(key).unwrap_or(0) + 1
      if count > largest {
        largest = count
      }
      parents[key] = count
    }
  }
  match req.kind {
    "linked" => linked
    "unlinked" => rows.length() - linked
    _ => largest
  }
}

///|
fn coverage_count(
  req : CoverageRequirement,
  table : Table,
  rows : Array[Map[String, Json]],
  roots : Map[String, Map[String, Bool]],
) -> (Int32, Array[Int32]) {
  match req.kind {
    "rows" => (rows.length(), [])
    "roots" => (roots[table.name].length(), [])
    "examples" => example_coverage(req, rows)
    _ => (relationship_coverage(req, table, rows), [])
  }
}

///|
/// Verify that a fixture retains the cases it was meant to exercise: row
/// kinds, nullable relationships, and one-to-many fan-out.
pub fn measure_fixture_coverage(
  spec : Spec,
  data : Dataset,
  goal : CoverageSpec,
) -> FixtureCoverage raise BranchError {
  verify_branch(spec, data)
  require(goal.version == 1, "unsupported fixture coverage version")
  require(!goal.requirements.is_empty(), "coverage goal has no requirements")
  let tables : Map[String, Table] = Map([])
  let roots : Map[String, Map[String, Bool]] = Map([])
  for table in spec.tables {
    tables[table.name] = table
    roots[table.name] = Map([])
  }
  for root in spec.roots {
    for key in root.keys {
      roots[root.table][Json::array(key).stringify()] = true
    }
  }
  let measures : Array[CoverageMeasure] = []
  let seen : Map[String, Bool] = Map([])
  for req in goal.requirements {
    guard tables.get(req.table) is Some(table) else {
      raise Invalid("coverage table is not selected")
    }
    validate_coverage_requirement(req, table)
    require(!seen.contains(req.id), "duplicate coverage identifier: \{req.id}")
    seen[req.id] = true
    let (observed, missing_examples) = coverage_count(
      req,
      table,
      data.tables[req.table],
      roots,
    )
    measures.push({
      id: req.id,
      kind: req.kind,
      observed,
      required: req.minimum,
      missing_examples,
      covered: observed >= req.minimum,
    })
  }
  { covered: measures.all(fn(measure) { measure.covered }), measures, }
}
