///|
fn dispatch(operation : String, input : String) -> String raise {
  let json = @json.parse(input)
  guard json is Object(params) else {
    raise @branch.Invalid("request must be an object")
  }
  if operation == "catalog-sql" {
    guard params.get("schema") is Some(String(schema)) else {
      raise @branch.Invalid("missing schema")
    }
    return @branch.inspect_catalog_sql(schema)
  }
  if operation == "recipe" {
    guard params.get("catalog") is Some(meta) &&
      params.get("scope") is Some(scope) else {
      raise @branch.Invalid("missing catalog or scope")
    }
    let catalog : @branch.Catalog = @json.from_json(meta)
    let request : @branch.RecipeScope = @json.from_json(scope)
    return @branch.build_recipe(catalog, request).to_json().stringify()
  }
  guard json is Object(fields) && fields.get("spec") is Some(spec_json) else {
    raise @branch.Invalid("missing recipe")
  }
  let spec : @branch.Spec = @json.from_json(spec_json)
  match operation {
    "capture-sql"
    | "indexed-capture-sql"
    | "import-csv"
    | "check-policy"
    | "audit" =>
      if spec_json != spec.to_json() {
        raise @branch.Invalid("recipe contains undeclared fields")
      }
    _ => ()
  }
  if operation == "capture-sql" {
    return @branch.capture_sql(spec)
  }
  if operation == "review-scope" {
    return @branch.review_scope(spec).to_json().stringify()
  }
  if operation == "normalize-recipe" {
    return @branch.normalize_recipe(spec).to_json().stringify()
  }
  if operation == "indexed-capture-sql" {
    return @branch.indexed_capture_sql(spec)
  }
  if operation == "preflight" {
    guard params.get("catalog") is Some(meta) else {
      raise @branch.Invalid("missing catalog")
    }
    let catalog : @branch.Catalog = @json.from_json(meta)
    return @branch.preflight(
        spec,
        catalog,
        target=params.get("target") is Some(True),
      )
      .to_json()
      .stringify()
  }
  if operation == "schema-diff" {
    guard params.get("baseline") is Some(baseline) &&
      params.get("catalog") is Some(catalog) else {
      raise @branch.Invalid("missing baseline or candidate catalog")
    }
    return @branch.compare_catalogs(
        spec,
        @json.from_json(baseline),
        @json.from_json(catalog),
      )
      .to_json()
      .stringify()
  }
  if operation == "check-policy" {
    guard params.get("policy") is Some(policy) else {
      raise @branch.Invalid("missing policy")
    }
    return @branch.evaluate_policy(spec, @json.from_json(policy))
      .to_json()
      .stringify()
  }
  if operation == "select-roots-sql" {
    guard params.get("selection") is Some(selection) else {
      raise @branch.Invalid("missing root selection")
    }
    return @branch.select_roots_sql(spec, @json.from_json(selection))
  }
  if operation == "freeze-roots" {
    guard params.get("roots") is Some(roots) else {
      raise @branch.Invalid("missing resolved roots")
    }
    return @branch.freeze_roots(spec, @json.from_json(roots))
      .to_json()
      .stringify()
  }
  if operation == "probe-sql" {
    guard params.get("suite") is Some(suite) else {
      raise @branch.Invalid("missing probe suite")
    }
    return @branch.probe_suite_sql(spec, @json.from_json(suite))
  }
  if operation == "probe-diff" {
    guard params.get("before") is Some(before) &&
      params.get("after") is Some(after) else {
      raise @branch.Invalid("missing probe observations")
    }
    return @branch.compare_probes(
        @json.from_json(before),
        @json.from_json(after),
      )
      .to_json()
      .stringify()
  }
  if operation == "observation-diff" {
    guard params.get("before") is Some(before) &&
      params.get("after") is Some(after) else {
      raise @branch.Invalid("missing observations")
    }
    return @branch.compare_observations(
        spec,
        @json.from_json(before),
        @json.from_json(after),
      )
      .to_json()
      .stringify()
  }
  if operation == "import-csv" {
    guard params.get("files") is Some(files) else {
      raise @branch.Invalid("missing CSV tables")
    }
    return @branch.import_csv(spec, @json.from_json(files))
      .to_json()
      .stringify()
  }
  guard fields.get("data") is Some(data_json) else {
    raise @branch.Invalid("missing data")
  }
  let data : @branch.Dataset = @json.from_json(data_json)
  match operation {
    "project" => {
      guard params.get("projection") is Some(projection) else {
        raise @branch.Invalid("missing projection")
      }
      let (projected_spec, projected_data) = @branch.project_branch(
        spec,
        data,
        @json.from_json(projection),
      )
      @json.ToJson::to_json(
        Map([
          ("spec", projected_spec.to_json()),
          ("data", projected_data.to_json()),
        ]),
      ).stringify()
    }
    "normalize" => {
      let (normalized_spec, normalized_data) = @branch.normalize_branch(
        spec, data,
      )
      @json.ToJson::to_json(
        Map([
          ("spec", normalized_spec.to_json()),
          ("data", normalized_data.to_json()),
        ]),
      ).stringify()
    }
    "relationships" => {
      guard params.get("rules") is Some(rules) else {
        raise @branch.Invalid("missing relationship rules")
      }
      @branch.check_relationships(spec, data, @json.from_json(rules))
      .to_json()
      .stringify()
    }
    "estimate-replay" => {
      guard params.get("catalog") is Some(catalog) &&
        params.get("limits") is Some(limits) else {
        raise @branch.Invalid("missing target catalog or replay limits")
      }
      @branch.estimate_replay(
        spec,
        data,
        @json.from_json(catalog),
        @json.from_json(limits),
      )
      .to_json()
      .stringify()
    }
    "guard-types" => {
      guard params.get("source") is Some(source) &&
        params.get("target") is Some(target) else {
        raise @branch.Invalid("missing source or target catalog")
      }
      @branch.guard_target_types(
        spec,
        data,
        @json.from_json(source),
        @json.from_json(target),
      )
      .to_json()
      .stringify()
    }
    "observe-sql" => {
      guard params.get("catalog") is Some(catalog) &&
        params.get("suite") is Some(suite) else {
        raise @branch.Invalid("missing target catalog or probe suite")
      }
      @branch.observe_replay_sql(
        spec,
        data,
        @json.from_json(catalog),
        @json.from_json(suite),
      )
    }
    "reduce" => {
      guard params.get("goal") is Some(goal) else {
        raise @branch.Invalid("missing reduction goal")
      }
      @branch.reduce_fixture(spec, data, @json.from_json(goal))
      .to_json()
      .stringify()
    }
    "coverage" => {
      guard params.get("goal") is Some(goal) else {
        raise @branch.Invalid("missing coverage definition")
      }
      @branch.measure_fixture_coverage(spec, data, @json.from_json(goal))
      .to_json()
      .stringify()
    }
    "export-csv" =>
      @json.ToJson::to_json(@branch.export_csv(spec, data)).stringify()
    "rekey" => {
      guard params.get("rekey") is Some(rekey) &&
        params.get("catalog") is Some(catalog) else {
        raise @branch.Invalid("missing rekey rules or catalog")
      }
      let (next_spec, next_data) = @branch.rekey_branch(
        spec,
        data,
        @json.from_json(rekey),
        @json.from_json(catalog),
      )
      @json.ToJson::to_json(
        Map([("spec", next_spec.to_json()), ("data", next_data.to_json())]),
      ).stringify()
    }
    "edit" => {
      guard params.get("edits") is Some(edits) else {
        raise @branch.Invalid("missing fixture edits")
      }
      @branch.edit_fixture(spec, data, @json.from_json(edits))
      .to_json()
      .stringify()
    }
    "partition" => {
      guard params.get("groups") is Some(groups) else {
        raise @branch.Invalid("missing case groups")
      }
      @json.ToJson::to_json(
        @branch.partition_branch(spec, data, @json.from_json(groups)),
      ).stringify()
    }
    "compose" => {
      guard params.get("branches") is Some(Array(inputs)) &&
        params.get("limit") is Some(limit) else {
        raise @branch.Invalid("missing branches or row limit")
      }
      let artifacts : Array[(@branch.Spec, @branch.Dataset)] = [(spec, data)]
      for branch in inputs {
        guard branch is Object(fields) &&
          fields.get("spec") is Some(other_spec) &&
          fields.get("data") is Some(other_data) else {
          raise @branch.Invalid("malformed input branch")
        }
        artifacts.push(
          (@json.from_json(other_spec), @json.from_json(other_data)),
        )
      }
      let (combined_spec, combined_data) = @branch.compose_branches(
        artifacts,
        @json.from_json(limit),
      )
      let payload = Map([
        ("spec", combined_spec.to_json()),
        ("data", combined_data.to_json()),
      ])
      @json.ToJson::to_json(payload).stringify()
    }
    "regression" => {
      guard params.get("plan") is Some(plan) &&
        params.get("digest") is Some(String(digest)) else {
        raise @branch.Invalid("missing regression plan or candidate digest")
      }
      let baseline = match params.get("baseline") {
        Some(Object(base)) => {
          guard base.get("spec") is Some(base_spec) &&
            base.get("data") is Some(base_data) else {
            raise @branch.Invalid("missing baseline fields")
          }
          Some((@json.from_json(base_spec), @json.from_json(base_data)))
        }
        None => None
        _ => raise @branch.Invalid("invalid baseline")
      }
      let target = params
        .get("catalog")
        .map(fn(value) raise { @json.from_json(value) })
      let receipt = params
        .get("receipt")
        .map(fn(value) raise { @json.from_json(value) })
      @branch.run_regression(@json.from_json(plan), {
        candidate_recipe: spec,
        candidate: data,
        candidate_digest: digest,
        baseline,
        target,
        receipt,
      })
      .to_json()
      .stringify()
    }
    "merge" => {
      guard params.get("left") is Some(left) &&
        params.get("right") is Some(right) else {
        raise @branch.Invalid("missing merge inputs")
      }
      @branch.merge_branches(
        spec,
        data,
        @json.from_json(left),
        @json.from_json(right),
      )
      .to_json()
      .stringify()
    }
    "apply-delta" => {
      guard params.get("delta") is Some(patch) else {
        raise @branch.Invalid("missing delta")
      }
      let (output_spec, output_data) = @branch.apply_delta(
        spec,
        data,
        @json.from_json(patch),
        reverse=params.get("reverse") is Some(True),
      )
      let out : Map[String, Json] = Map([
        ("spec", output_spec.to_json()),
        ("data", output_data.to_json()),
      ])
      @json.ToJson::to_json(out).stringify()
    }
    "plan-replay" | "ordered-restore-sql" | "ordered-rehearse-sql" => {
      guard params.get("catalog") is Some(meta) else {
        raise @branch.Invalid("missing target catalog")
      }
      let catalog : @branch.Catalog = @json.from_json(meta)
      if operation == "plan-replay" {
        @branch.plan_replay(spec, data, catalog).to_json().stringify()
      } else {
        @branch.ordered_replay_sql(
          spec,
          data,
          catalog,
          commit=operation == "ordered-restore-sql",
        )
      }
    }
    "audit" => {
      guard params.get("policy") is Some(policy) else {
        raise @branch.Invalid("missing policy")
      }
      @branch.audit_branch(spec, data, @json.from_json(policy))
      .to_json()
      .stringify()
    }
    "explain" => @branch.explain_branch(spec, data).to_json().stringify()
    "diff" | "make-delta" | "baseline" => {
      guard params.get("candidate") is Some(Object(candidate)) &&
        candidate.get("spec") is Some(new_spec) &&
        candidate.get("data") is Some(new_data) else {
        raise @branch.Invalid("missing candidate recipe or data")
      }
      if operation == "make-delta" {
        return @branch.create_delta(
            spec,
            data,
            @json.from_json(new_spec),
            @json.from_json(new_data),
          )
          .to_json()
          .stringify()
      }
      if operation == "baseline" {
        guard params.get("budget") is Some(budget) else {
          raise @branch.Invalid("missing difference budget")
        }
        return @branch.enforce_baseline(
            spec,
            data,
            @json.from_json(new_spec),
            @json.from_json(new_data),
            @json.from_json(budget),
          )
          .to_json()
          .stringify()
      }
      @branch.compare_branches(
        spec,
        data,
        @json.from_json(new_spec),
        @json.from_json(new_data),
      )
      .to_json()
      .stringify()
    }
    "contract" => {
      guard params.get("contract") is Some(contract) else {
        raise @branch.Invalid("missing data contract")
      }
      @branch.check_contract(spec, data, @json.from_json(contract))
      .to_json()
      .stringify()
    }
    "slice" | "slice-scanned" => {
      if operation == "slice-scanned" {
        @branch.check_capture_size(data)
      }
      @json.ToJson::to_json(@branch.slice(spec, data)).stringify()
    }
    "verify" => {
      @branch.verify_branch(spec, data)
      "ok"
    }
    "restore-sql" => @branch.restore_sql(spec, data)
    "rehearse-sql" => @branch.rehearse_sql(spec, data)
    _ => raise @branch.Invalid("unknown engine operation")
  }
}

///|
fn main {
  println(dispatch(node_command(), node_read())) catch {
    @branch.Invalid(message) => node_error(message)
    _ => node_error("malformed JSON or incompatible recipe/data format")
  }
}
