///|
#derive(ToJson)
pub(all) struct ReplayTableWork {
  table : String
  rows : Int32
  statements : Int32
  payload_characters : Int64
  null_cells : Int64
}

///|
#derive(FromJson, ToJson)
pub(all) struct ReplayLimit {
  version : Int32
  max_rows : Int32
  max_statements : Int32
  max_payload_characters : Int64
  max_statement_rows : Int32
}

///|
#derive(ToJson)
pub(all) struct ReplayEstimate {
  permitted : Bool
  tables : Array[ReplayTableWork]
  total_rows : Int32
  total_statements : Int32
  total_payload_characters : Int64
  findings : Array[Finding]
}

///|
pub extend ReplayLimit with @json.FromJson::{from_json}

///|
pub extend ReplayLimit with @json.ToJson::{to_json}

///|
pub extend ReplayTableWork with @json.ToJson::{to_json}

///|
pub extend ReplayEstimate with @json.ToJson::{to_json}

///|
fn measure_batch(
  nodes : Array[ReplayNode],
  batch : InsertBatch,
) -> (Int64, Int64) {
  let mut payload : Int64 = 0
  let mut null_cells : Int64 = 0
  for position in batch.positions {
    let row = nodes[position].row
    for column in batch.table.columns {
      match row[column] {
        String(value) => payload += literal(value).length().to_int64()
        Null => {
          payload += 4
          null_cells += 1
        }
        _ => ()
      }
    }
  }
  (payload, null_cells)
}

///|
/// Common unattended limits, intentionally lower than the CLI process cap.
pub fn default_replay_limit() -> ReplayLimit {
  {
    version: 1,
    max_rows: 50000,
    max_statements: 10000,
    max_payload_characters: 16L * 1024L * 1024L,
    max_statement_rows: 50000,
  }
}

///|
fn empty_table_work(table : String) -> ReplayTableWork {
  { table, rows: 0, statements: 0, payload_characters: 0, null_cells: 0, }
}

///|
fn validate_limits(limits : ReplayLimit) -> Unit raise BranchError {
  require(limits.version == 1, "unsupported replay limit version")
  require(limits.max_rows > 0, "replay limit needs a positive row maximum")
  require(
    limits.max_statements > 0,
    "replay limit needs a positive statement maximum",
  )
  require(
    limits.max_payload_characters > 0,
    "replay limit needs a positive payload maximum",
  )
  require(
    limits.max_statement_rows > 0,
    "replay limit needs a positive batch maximum",
  )
}

///|
fn replay_limit_findings(
  plan : OrderedReplay,
  limit : ReplayLimit,
  characters : Int64,
  findings : Array[Finding],
) -> Unit {
  if plan.nodes.length() > limit.max_rows {
    issue(
      findings, "error", "replay-row-limit", "", "replay exceeds the row limit",
    )
  }
  if plan.batches.length() > limit.max_statements {
    issue(
      findings, "error", "replay-statement-limit", "", "replay exceeds the INSERT statement limit",
    )
  }
  if characters > limit.max_payload_characters {
    issue(
      findings, "error", "replay-payload-limit", "", "escaped SQL value literals exceed the character limit",
    )
  }
}

///|
/// Estimate actual ordered INSERT work before executing anything against the
/// database. Character counts are escaped value literals only, excluding SQL
/// scaffolding; they do not claim network size or server memory use.
pub fn estimate_replay(
  spec : Spec,
  data : Dataset,
  catalog : Catalog,
  limit : ReplayLimit,
) -> ReplayEstimate raise BranchError {
  validate_limits(limit)
  let plan = order_replay(spec, data, catalog)
  let findings : Array[Finding] = []
  let stats : Map[String, ReplayTableWork] = Map([])
  let mut total_characters : Int64 = 0
  for table in spec.tables {
    stats[table.name] = empty_table_work(table.name)
  }
  for batch in plan.batches {
    let size = batch.positions.length()
    let name = batch.table.name
    let before = stats[name]
    if size > limit.max_statement_rows {
      issue(
        findings, "error", "replay-batch-limit", name, "one ordered statement exceeds the permitted row count",
      )
    }
    let (characters, nulls) = measure_batch(plan.nodes, batch)
    total_characters += characters
    stats[name] = {
      table: name,
      rows: before.rows + size,
      statements: before.statements + 1,
      payload_characters: before.payload_characters + characters,
      null_cells: before.null_cells + nulls,
    }
  }
  replay_limit_findings(plan, limit, total_characters, findings)
  {
    permitted: findings.is_empty(),
    tables: spec.tables.map(fn(table) { stats[table.name] }),
    total_rows: plan.nodes.length(),
    total_statements: plan.batches.length(),
    total_payload_characters: total_characters,
    findings,
  }
}
