///|
#derive(FromJson, ToJson)
pub(all) struct RegressionPlan {
  version : Int32
  name : String
  policy : DataPolicy?
  contracts : Array[DataContract]
  budget : DifferenceBudget?
  maximum_depth : Int32?
  coverage : CoverageSpec?
  relationships : RelationshipContract?
  replay_limit : ReplayLimit?
  rehearsal_required : Bool
  target_required : Bool?
  warnings_are_errors : Bool?
}

///|
#derive(FromJson, ToJson)
pub(all) struct ReplayReceipt {
  version : Int32
  sha256 : String
  status : String
  server_version : String
  database : String
}

///|
#derive(ToJson)
pub(all) struct RegressionOutcome {
  plan : String
  passed : Bool
  stages : Array[RegressionStage]
}

///|
#derive(ToJson)
pub(all) struct RegressionStage {
  name : String
  status : String
  details : Json
}

///|
pub extend RegressionPlan with @json.FromJson::{from_json}

///|
pub extend RegressionPlan with @json.ToJson::{to_json}

///|
pub extend ReplayReceipt with @json.FromJson::{from_json}

///|
pub extend ReplayReceipt with @json.ToJson::{to_json}

///|
pub extend RegressionOutcome with @json.ToJson::{to_json}

///|
pub extend RegressionStage with @json.ToJson::{to_json}

///|
pub(all) struct RegressionInputs {
  candidate_recipe : Spec
  candidate : Dataset
  candidate_digest : String
  baseline : (Spec, Dataset)?
  target : Catalog?
  receipt : ReplayReceipt?
}

///|
fn valid_digest(s : String) -> Bool {
  s.length() == 64 &&
  s.iter().all(fn(c) { (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') })
}

///|
fn stage(
  stages : Array[RegressionStage],
  name : String,
  passed : Bool,
  details : Json,
) -> Unit {
  stages.push({
    name,
    status: if passed {
      "passed"
    } else {
      "failed"
    },
    details,
  })
}

///|
fn missing_stage(stages : Array[RegressionStage], name : String) -> Unit {
  stages.push({ name, status: "missing", details: Json::null(), })
}

///|
fn report_rehearsal(
  input : RegressionInputs,
  stages : Array[RegressionStage],
  required : Bool,
) -> Unit {
  match input.receipt {
    None => if required { missing_stage(stages, "rehearsal") }
    Some(receipt) => {
      let ok = receipt.version == 1 &&
        receipt.status == "checked-and-rolled-back" &&
        receipt.sha256 == input.candidate_digest &&
        !receipt.server_version.is_empty() &&
        receipt.database.has_prefix("moonbranch_")
      stage(stages, "rehearsal", ok, receipt.to_json())
    }
  }
}

///|
/// Combine independent regression evidence without confusing a skipped
/// rehearsal with a successful replay. Receipts are local evidence, not signed.
pub fn run_regression(
  plan : RegressionPlan,
  input : RegressionInputs,
) -> RegressionOutcome raise BranchError {
  require(plan.version == 1, "unsupported regression plan version")
  require(valid_name(plan.name), "regression plan needs a lowercase identifier")
  require(
    valid_digest(input.candidate_digest),
    "invalid candidate artifact digest",
  )
  let spec = input.candidate_recipe
  let dataset = input.candidate
  let summary = explain_branch(spec, dataset)
  let stages : Array[RegressionStage] = []
  stage(stages, "closure", true, summary.to_json())
  if plan.maximum_depth is Some(depth) {
    require(depth >= 0, "maximum dependency depth must be non-negative")
    let mut actual = 0
    for table in summary.tables {
      if table.maximum_distance > actual {
        actual = table.maximum_distance
      }
    }
    let details : Map[String, Int32] = Map([
      ("observed", actual),
      ("maximum", depth),
    ])
    stage(
      stages,
      "dependency-depth",
      actual <= depth,
      @json.ToJson::to_json(details),
    )
  }
  if plan.policy is Some(policy) {
    let report = audit_branch(spec, dataset, policy)
    stage(stages, "export-policy", report.allowed, report.to_json())
  }
  for i, contract in plan.contracts {
    let report = check_contract(spec, dataset, contract)
    stage(stages, "contract-\{i + 1}", report.passed, report.to_json())
  }
  if plan.coverage is Some(goal) {
    let report = measure_fixture_coverage(spec, dataset, goal)
    stage(stages, "fixture-coverage", report.covered, report.to_json())
  }
  if plan.relationships is Some(rules) {
    let report = check_relationships(spec, dataset, rules)
    stage(stages, "relationship-contract", report.passed, report.to_json())
  }
  if plan.budget is Some(budget) {
    if input.baseline is Some((old_spec, old_data)) {
      let report = enforce_baseline(old_spec, old_data, spec, dataset, budget)
      stage(stages, "baseline-budget", report.passed, report.to_json())
    } else {
      missing_stage(stages, "baseline-budget")
    }
  }
  if input.target is Some(target) {
    let report = preflight(spec, target, target=true)
    let has_warnings = report.findings.any(fn(f) { f.level == "warning" })
    let can_replay = report.compatible &&
      !(plan.warnings_are_errors.unwrap_or(false) && has_warnings)
    stage(stages, "target-preflight", can_replay, report.to_json())
    if can_replay {
      let schedule = Some(plan_replay(spec, dataset, target)) catch {
        _ => None
      }
      if schedule is Some(ordered) {
        stage(stages, "replay-order", true, ordered.to_json())
        if plan.replay_limit is Some(limits) {
          let work = estimate_replay(spec, dataset, target, limits)
          stage(stages, "replay-budget", work.permitted, work.to_json())
        }
      } else {
        stage(
          stages,
          "replay-order",
          false,
          Json::string("immediate dependencies could not be ordered"),
        )
      }
    } else if plan.replay_limit is Some(_) {
      missing_stage(stages, "replay-budget")
    }
  } else {
    if plan.target_required.unwrap_or(false) {
      missing_stage(stages, "target-preflight")
    }
    if plan.replay_limit is Some(_) {
      missing_stage(stages, "replay-budget")
    }
  }
  report_rehearsal(input, stages, plan.rehearsal_required)
  {
    plan: plan.name,
    passed: stages.all(fn(entry) { entry.status == "passed" }),
    stages,
  }
}
