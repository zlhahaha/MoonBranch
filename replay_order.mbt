///|
priv struct ReplayNode {
  id : RowRef
  row : Map[String, Json]
  blocked_by : Array[Int32]
  dependents : Array[Int32]
}

///|
#derive(ToJson)
pub(all) struct ReplayBatch {
  table : String
  size : Int32
}

///|
#derive(ToJson)
pub(all) struct ReplaySchedule {
  batches : Array[ReplayBatch]
  rows : Int32
  deferred_relationships : Int32
}

///|
pub extend ReplayBatch with @json.ToJson::{to_json}

///|
pub extend ReplaySchedule with @json.ToJson::{to_json}

///|
priv struct InsertBatch {
  table : Table
  positions : Array[Int32]
}

///|
priv struct OrderedReplay {
  nodes : Array[ReplayNode]
  batches : Array[InsertBatch]
  deferred_relationships : Int32
}

///|
fn deferral_index(
  spec : Spec,
  catalog : Catalog,
) -> Map[(String, Int32), Bool] raise BranchError {
  let report = preflight(spec, catalog, target=true)
  if !report.compatible {
    for finding in report.findings {
      if finding.level == "error" {
        raise Invalid("replay preflight: \{finding.code} at \{finding.table}")
      }
    }
  }
  let by_table = catalog_index(catalog)
  let result : Map[(String, Int32), Bool] = Map([])
  for table in spec.tables {
    for i, fk in table.foreign_keys {
      for actual in by_table[table.name].foreign_keys {
        if corresponds(fk, actual, spec.schema) {
          result[(table.name, i)] = actual.deferrable
        }
      }
    }
  }
  result
}

///|
fn initialize_replay(
  spec : Spec,
  data : Dataset,
) -> (Array[ReplayNode], Map[(String, String), Int32]) {
  let nodes : Array[ReplayNode] = []
  let lookup : Map[(String, String), Int32] = Map([])
  for table in spec.tables {
    for row in data.tables[table.name] {
      if row_key(row, table.key) is Some(key) {
        lookup[(table.name, key)] = nodes.length()
        nodes.push({
          id: { table: table.name, key, },
          row,
          blocked_by: [],
          dependents: [],
        })
      }
    }
  }
  (nodes, lookup)
}

///|
fn attach_replay_edges(
  spec : Spec,
  nodes : Array[ReplayNode],
  lookup : Map[(String, String), Int32],
  deferrable : Map[(String, Int32), Bool],
) -> Int32 {
  let by_name : Map[String, Table] = Map([])
  for table in spec.tables {
    by_name[table.name] = table
  }
  let mut deferred = 0
  for pos, node in nodes {
    let table = by_name[node.id.table]
    let parents : Map[Int32, Bool] = Map([])
    for i, edge in table.foreign_keys {
      if row_key(node.row, edge.columns) is Some(key) {
        if deferrable.get((table.name, i)).unwrap_or(false) {
          deferred += 1
        } else {
          let parent = lookup[(edge.parent, key)]
          if parent != pos && !parents.contains(parent) {
            parents[parent] = true
            node.blocked_by.push(parent)
            nodes[parent].dependents.push(pos)
          }
        }
      }
    }
  }
  deferred
}

///|
// Immediate cycles can be inserted in one statement only when every member
// belongs to the same table. Find SCCs without recursion on the host stack.
fn strongly_connected(nodes : Array[ReplayNode]) -> Array[Array[Int32]] {
  let seen = Array::make(nodes.length(), false)
  let finished : Array[Int32] = []
  for top = 0; top < nodes.length(); top = top + 1 {
    if seen[top] {
      continue
    }
    let stack : Array[(Int32, Int32)] = [(top, 0)]
    seen[top] = true
    while !stack.is_empty() {
      let i = stack.length() - 1
      let (node, offset) = stack[i]
      if offset >= nodes[node].blocked_by.length() {
        ignore(stack.pop())
        finished.push(node)
      } else {
        let next = nodes[node].blocked_by[offset]
        stack[i] = (node, offset + 1)
        if !seen[next] {
          seen[next] = true
          stack.push((next, 0))
        }
      }
    }
  }
  let assigned = Array::make(nodes.length(), false)
  let groups : Array[Array[Int32]] = []
  for i = finished.length() - 1; i >= 0; i = i - 1 {
    let top = finished[i]
    if assigned[top] {
      continue
    }
    let group : Array[Int32] = [top]
    assigned[top] = true
    for j = 0; j < group.length(); j = j + 1 {
      for next in nodes[group[j]].dependents {
        if !assigned[next] {
          assigned[next] = true
          group.push(next)
        }
      }
    }
    group.sort()
    groups.push(group)
  }
  groups
}

///|
fn schedule_batches(
  spec : Spec,
  nodes : Array[ReplayNode],
  groups : Array[Array[Int32]],
) -> Array[InsertBatch] raise BranchError {
  let by_name : Map[String, Table] = Map([])
  for table in spec.tables {
    by_name[table.name] = table
  }
  let group_of = Array::make(nodes.length(), -1)
  for group_id, group in groups {
    let table = nodes[group[0]].id.table
    for node in group {
      require(
        nodes[node].id.table == table,
        "immediate cross-table foreign key cycle cannot be replayed",
      )
      group_of[node] = group_id
    }
  }
  let remaining = Array::make(groups.length(), 0)
  let unlock : Array[Array[Int32]] = []
  for _ in groups {
    unlock.push([])
  }
  for i, group in groups {
    let seen : Map[Int32, Bool] = Map([])
    for id in group {
      for dependency in nodes[id].blocked_by {
        let parent = group_of[dependency]
        if parent != i && !seen.contains(parent) {
          seen[parent] = true
          remaining[i] += 1
          unlock[parent].push(i)
        }
      }
    }
  }
  let ready : Array[Int32] = []
  for i, wait in remaining {
    if wait == 0 {
      ready.push(i)
    }
  }
  let batches : Array[InsertBatch] = []
  for i = 0; i < ready.length(); i = i + 1 {
    let id = ready[i]
    let group = groups[id]
    let table = nodes[group[0]].id.table
    match batches.last() {
      Some(batch) if batch.table.name == table => batch.positions.append(group)
      _ => batches.push({ table: by_name[table], positions: group.copy(), })
    }
    for dependent in unlock[id] {
      remaining[dependent] -= 1
      if remaining[dependent] == 0 {
        ready.push(dependent)
      }
    }
  }
  require(
    ready.length() == groups.length(),
    "could not order replay dependencies",
  )
  batches
}

///|
fn order_replay(
  spec : Spec,
  data : Dataset,
  catalog : Catalog,
) -> OrderedReplay raise BranchError {
  verify_branch(spec, data)
  let deferrable = deferral_index(spec, catalog)
  let (nodes, lookup) = initialize_replay(spec, data)
  let deferred_relationships = attach_replay_edges(
    spec, nodes, lookup, deferrable,
  )
  let groups = strongly_connected(nodes)
  let batches = schedule_batches(spec, nodes, groups)
  { nodes, batches, deferred_relationships, }
}

///|
/// Row-aware scheduling allows schemas with cyclic tables but acyclic data;
/// deferrable edges do not prevent a batch from running.
pub fn plan_replay(
  spec : Spec,
  data : Dataset,
  catalog : Catalog,
) -> ReplaySchedule raise BranchError {
  let plan = order_replay(spec, data, catalog)
  {
    batches: plan.batches.map(fn(batch) {
      { table: batch.table.name, size: batch.positions.length(), }
    }),
    rows: plan.nodes.length(),
    deferred_relationships: plan.deferred_relationships,
  }
}
