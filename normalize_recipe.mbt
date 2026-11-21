///|
fn normalize_fk_order(
  foreign_keys : Array[ForeignKey],
) -> Array[(String, ForeignKey)] {
  let entries = foreign_keys.map(fn(fk) { (fk.to_json().stringify(), fk) })
  entries.sort_by(fn(a, b) { a.0.compare(b.0) })
  entries
}

///|
fn stable_tables(spec : Spec) -> (Array[Table], Map[(String, Int32), Int32]) {
  let result : Array[Table] = []
  let indexes : Map[(String, Int32), Int32] = Map([])
  for table in spec.tables {
    let order = normalize_fk_order(table.foreign_keys)
    let positions : Map[String, Int32] = Map([])
    for i, pair in order {
      positions[pair.0] = i
    }
    for i, original in table.foreign_keys {
      indexes[(table.name, i)] = positions[original.to_json().stringify()]
    }
    let cols = table.columns.copy()
    cols.sort()
    result.push({
      ..table,
      columns: cols,
      foreign_keys: order.map(fn(pair) { pair.1 }),
    })
  }
  result.sort_by(fn(a, b) { a.name.compare(b.name) })
  (result, indexes)
}

///|
fn stable_follow(
  spec : Spec,
  indexes : Map[(String, Int32), Int32],
) -> Array[Follow] {
  let result : Array[Follow] = []
  let seen : Map[(String, Int32), Bool] = Map([])
  for edge in spec.follow {
    let index = indexes[(edge.child, edge.foreign_key)]
    let slot = (edge.child, index)
    if !seen.contains(slot) {
      result.push({ ..edge, foreign_key: index, })
      seen[slot] = true
    }
  }
  result.sort_by(fn(a, b) {
    if a.child == b.child {
      a.foreign_key.compare(b.foreign_key)
    } else {
      a.child.compare(b.child)
    }
  })
  result
}

///|
fn stable_roots(spec : Spec) -> Array[Root] {
  let unique = flatten_roots(spec)
  unique.sort_by(fn(a, b) {
    let cmp = a.table.compare(b.table)
    if cmp == 0 {
      Json::array(a.key).stringify().compare(Json::array(b.key).stringify())
    } else {
      cmp
    }
  })
  group_roots(unique)
}

///|
/// Explicit opt-in: change only representation. Source column and root
/// ordering in existing artifacts stays untouched unless requested.
pub fn normalize_recipe(spec : Spec) -> Spec raise BranchError {
  validate(spec)
  let (tables, indexes) = stable_tables(spec)
  let masks = spec.masks.copy()
  masks.sort_by(fn(a, b) {
    if a.table == b.table {
      a.column.compare(b.column)
    } else {
      a.table.compare(b.table)
    }
  })
  {
    ..spec,
    tables,
    roots: stable_roots(spec),
    follow: stable_follow(spec, indexes),
    masks,
  }
}

///|
/// Normalize a verified branch to make differently ordered but equivalent
/// recipes comparable at the artifact level; no new rows are read.
pub fn normalize_branch(
  spec : Spec,
  data : Dataset,
) -> (Spec, Dataset) raise BranchError {
  verify_branch(spec, data)
  let ordered = normalize_recipe(spec)
  let converted = canonical_dataset(ordered, index_rows(spec, data))
  verify_branch(ordered, converted)
  (ordered, converted)
}
