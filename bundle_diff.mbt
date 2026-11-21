///|
#derive(FromJson, ToJson)
pub(all) struct SessionReport {
  version : Int32
  suite_digest : String
  results : Array[ProbeResult]
}

///|
#derive(FromJson, ToJson)
pub(all) struct ReplayObservation {
  version : Int32
  artifact_digest : String
  catalog : Catalog
  probes : SessionReport
  rehearsal : ReplayReceipt
}

///|
#derive(ToJson)
pub(all) struct ObservationVerdict {
  passed : Bool
  schema : SchemaComparison
  probes : ProbeComparison
  findings : Array[Finding]
}

///|
pub extend SessionReport with @json.FromJson::{from_json}

///|
pub extend SessionReport with @json.ToJson::{to_json}

///|
pub extend ReplayObservation with @json.FromJson::{from_json}

///|
pub extend ReplayObservation with @json.ToJson::{to_json}

///|
pub extend ObservationVerdict with @json.ToJson::{to_json}

///|
fn check_observation(input : ReplayObservation) -> Unit raise BranchError {
  require(
    input.version == 1 && input.probes.version == 1,
    "unsupported observation version",
  )
  require(
    valid_digest(input.artifact_digest),
    "invalid observation artifact digest",
  )
  require(
    valid_digest(input.probes.suite_digest),
    "invalid observation probe digest",
  )
  require(input.rehearsal.version == 1, "unsupported rehearsal receipt version")
  require(
    input.rehearsal.sha256 == input.artifact_digest,
    "rehearsal and observation refer to different branches",
  )
  require(
    input.rehearsal.status == "checked-and-rolled-back",
    "observation requires a successful rehearsal",
  )
  require(
    !input.rehearsal.server_version.is_empty(),
    "observation is missing server version",
  )
  require(
    input.rehearsal.database.has_prefix("moonbranch_"),
    "observations require a disposable named database",
  )
}

///|
pub fn compare_observations(
  spec : Spec,
  old : ReplayObservation,
  new : ReplayObservation,
) -> ObservationVerdict raise BranchError {
  check_observation(old)
  check_observation(new)
  require(
    old.artifact_digest == new.artifact_digest,
    "observations used different input fixtures",
  )
  require(
    old.probes.suite_digest == new.probes.suite_digest,
    "observations used different query suites",
  )
  let schema = compare_catalogs(spec, old.catalog, new.catalog)
  let probes = compare_probes(old.probes.results, new.probes.results)
  let findings : Array[Finding] = []
  if old.rehearsal.server_version != new.rehearsal.server_version {
    issue(
      findings, "info", "server-version-differs", "", "PostgreSQL version differs across observations",
    )
  }
  for probe in probes.cases {
    if probe.status == "overflow" {
      issue(
        findings,
        "error",
        "probe-group-limit",
        "",
        "probe output was incomplete: \{probe.name}",
      )
    }
  }
  { passed: schema.compatible && probes.passed, schema, probes, findings, }
}
