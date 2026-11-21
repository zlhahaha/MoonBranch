///|
#derive(ToJson)
pub(all) struct MergeConflict {
  table : String
  kind : String
  count : Int32
  columns : Array[String]
}

///|
#derive(ToJson)
pub(all) struct BranchMerge {
  merged : Bool
  conflicts : Array[MergeConflict]
  data : Dataset?
}

///|
pub extend MergeConflict with @json.ToJson::{to_json}

///|
pub extend BranchMerge with @json.ToJson::{to_json}

///|
priv struct MergeCounter {
  table : String
  conflicts : Map[String, Int32]
  columns : Map[String, Bool]
}

///|
fn note_conflict(summary : MergeCounter, kind : String) -> Unit {
  summary.conflicts[kind] = summary.conflicts.get(kind).unwrap_or(0) + 1
}

///|
fn merge_update(
  table : Table,
  base : Map[String, Json],
  left : Map[String, Json],
  right : Map[String, Json],
  summary : MergeCounter,
) -> Map[String, Json]? {
  let resolved : Map[String, Json] = Map([])
  let mut conflict = false
  for col in table.columns {
    let a = left[col]
    let b = right[col]
    if a == b || b == base[col] {
      resolved[col] = a
    } else if a == base[col] {
      resolved[col] = b
    } else {
      conflict = true
      summary.columns[col] = true
    }
  }
  if conflict {
    note_conflict(summary, "concurrent-update")
    None
  } else {
    Some(resolved)
  }
}

///|
fn reconcile_row(
  table : Table,
  before : Map[String, Json]?,
  left : Map[String, Json]?,
  right : Map[String, Json]?,
  summary : MergeCounter,
) -> Map[String, Json]? {
  if left == right || right == before {
    return left
  }
  if left == before {
    return right
  }
  match (before, left, right) {
    (Some(base), Some(a), Some(b)) => merge_update(table, base, a, b, summary)
    (None, Some(_), Some(_)) => {
      note_conflict(summary, "concurrent-add")
      None
    }
    _ => {
      note_conflict(summary, "delete-update")
      None
    }
  }
}

///|
fn merge_table(
  table : Table,
  before : Map[String, Map[String, Json]],
  left : Map[String, Map[String, Json]],
  right : Map[String, Map[String, Json]],
) -> (Map[String, Map[String, Json]], Array[MergeConflict]) {
  let keys : Map[String, Bool] = Map([])
  for source in [before, left, right] {
    for key, _ in source {
      keys[key] = true
    }
  }
  let summary : MergeCounter = {
    table: table.name,
    conflicts: Map([]),
    columns: Map([]),
  }
  let output : Map[String, Map[String, Json]] = Map([])
  for key, _ in keys {
    if reconcile_row(
        table,
        before.get(key),
        left.get(key),
        right.get(key),
        summary,
      )
      is Some(row) {
      output[key] = row
    }
  }
  let result : Array[MergeConflict] = []
  for kind in ["concurrent-add", "concurrent-update", "delete-update"] {
    if summary.conflicts.get(kind) is Some(count) {
      let columns = if kind == "concurrent-update" {
        table.columns.filter(fn(col) { summary.columns.contains(col) })
      } else {
        []
      }
      result.push({ table: summary.table, kind, count, columns, })
    }
  }
  (output, result)
}

///|
fn merge_fk_issues(
  recipe : Spec,
  indexed : Map[String, Map[String, Map[String, Json]]],
) -> Array[MergeConflict] {
  let conflicts : Array[MergeConflict] = []
  for table in recipe.tables {
    for fk in table.foreign_keys {
      let mut count = 0
      for _, row in indexed[table.name] {
        if row_key(row, fk.columns) is Some(parent) &&
          !indexed[fk.parent].contains(parent) {
          count += 1
        }
      }
      if count > 0 {
        conflicts.push({
          table: table.name,
          kind: "missing-parent",
          count,
          columns: fk.columns,
        })
      }
    }
  }
  conflicts
}

///|
/// Combine independent edits against a common branch. Conflicts omit row keys
/// and values. Callers must identify the actual common base by artifact digest.
pub fn merge_branches(
  recipe : Spec,
  base : Dataset,
  left : Dataset,
  right : Dataset,
) -> BranchMerge raise BranchError {
  for data in [base, left, right] {
    verify_branch(recipe, data)
  }
  let origin = index_rows(recipe, base)
  let lhs = index_rows(recipe, left)
  let rhs = index_rows(recipe, right)
  let merged : Map[String, Map[String, Map[String, Json]]] = Map([])
  let conflicts : Array[MergeConflict] = []
  for table in recipe.tables {
    let name = table.name
    let (rows, issues) = merge_table(table, origin[name], lhs[name], rhs[name])
    merged[name] = rows
    conflicts.append(issues)
  }
  if !conflicts.is_empty() {
    return { merged: false, conflicts, data: None, }
  }
  conflicts.append(merge_fk_issues(recipe, merged))
  let result = canonical_dataset(recipe, merged)
  if conflicts.is_empty() {
    let verdict = try {
      verify_branch(recipe, result)
      true
    } catch {
      _ => false
    }
    if !verdict {
      conflicts.push({
        table: "",
        kind: "scope-or-budget",
        count: 1,
        columns: [],
      })
    }
  }
  let valid = conflicts.is_empty()
  { merged: valid, conflicts, data: if valid { Some(result) } else { None }, }
}
