///|
#derive(ToJson)
pub(all) struct TableLineage {
  table : String
  total : Int32
  roots : Int32
  descendants : Int32
  dependencies : Int32
  maximum_distance : Int32
}

///|
#derive(ToJson)
pub(all) struct RelationshipLineage {
  child : String
  parent : String
  columns : Array[String]
  references : Array[String]
  linked_rows : Int32
  nullable_rows : Int32
  distinct_parents : Int32
  traversed_downward : Int32
}

///|
#derive(ToJson)
pub(all) struct Lineage {
  tables : Array[TableLineage]
  relationships : Array[RelationshipLineage]
  total : Int32
}

///|
pub extend TableLineage with @json.ToJson::{to_json}

///|
pub extend RelationshipLineage with @json.ToJson::{to_json}

///|
pub extend Lineage with @json.ToJson::{to_json}

///|
priv struct Cause {
  row : RowRef
  expand : Bool
  distance : Int32
}

///|
priv struct PathEntry {
  mut distance : Int32
  mut expanding : Bool
  mut dependency : Bool
}

///|
priv struct ChildPath {
  child : String
  reverse : Map[String, Array[String]]
}

///|
fn branch_paths(
  spec : Spec,
  rows : Map[String, Map[String, Map[String, Json]]],
) -> Map[String, Map[String, PathEntry]] {
  let paths : Map[String, Map[String, PathEntry]] = Map([])
  let tables : Map[String, Table] = Map([])
  let children : Map[String, Array[ChildPath]] = Map([])
  for table in spec.tables {
    paths[table.name] = Map([])
    tables[table.name] = table
    children[table.name] = []
  }
  for edge in spec.follow {
    let reverse : Map[String, Array[String]] = Map([])
    let fk = tables[edge.child].foreign_keys[edge.foreign_key]
    for key, row in rows[edge.child] {
      if row_key(row, fk.columns) is Some(parent) {
        if reverse.get(parent) is Some(keys) {
          keys.push(key)
        } else {
          reverse[parent] = [key]
        }
      }
    }
    children[edge.from].push({ child: edge.child, reverse, })
  }
  let pending : Array[Cause] = []
  for root in spec.roots {
    for key in root.keys {
      pending.push({
        row: { table: root.table, key: Json::array(key).stringify(), },
        expand: true,
        distance: 0,
      })
    }
  }
  for i = 0; i < pending.length(); i = i + 1 {
    let { row: { table, key, }, expand, distance, } = pending[i]
    let entry = match paths[table].get(key) {
      Some(entry) => entry
      None => {
        let new_entry = { distance, expanding: false, dependency: false, }
        paths[table][key] = new_entry
        new_entry
      }
    }
    if distance < entry.distance {
      entry.distance = distance
    }
    if !entry.dependency {
      entry.dependency = true
      for fk in tables[table].foreign_keys {
        if row_key(rows[table][key], fk.columns) is Some(parent) {
          pending.push({
            row: { table: fk.parent, key: parent, },
            expand: false,
            distance: distance + 1,
          })
        }
      }
    }
    if expand && !entry.expanding {
      entry.expanding = true
      for edge in children[table] {
        if edge.reverse.get(key) is Some(keys) {
          for child_key in keys {
            pending.push({
              row: { table: edge.child, key: child_key, },
              expand: true,
              distance: distance + 1,
            })
          }
        }
      }
    }
  }
  paths
}

///|
/// Summarize how a verified branch was reached without exposing row identities.
pub fn explain_branch(spec : Spec, data : Dataset) -> Lineage raise BranchError {
  verify_branch(spec, data)
  let rows = index_rows(spec, data)
  let paths = branch_paths(spec, rows)
  let tables : Array[TableLineage] = []
  let relationships : Array[RelationshipLineage] = []
  let mut total = 0
  for table in spec.tables {
    let mut roots = 0
    let mut descendants = 0
    let mut dependencies = 0
    let mut maximum_distance = 0
    for _, entry in paths[table.name] {
      if entry.distance == 0 {
        roots += 1
      } else if entry.expanding {
        descendants += 1
      } else {
        dependencies += 1
      }
      if entry.distance > maximum_distance {
        maximum_distance = entry.distance
      }
    }
    let count = roots + descendants + dependencies
    total += count
    tables.push({
      table: table.name,
      total: count,
      roots,
      descendants,
      dependencies,
      maximum_distance,
    })
    for index, fk in table.foreign_keys {
      let followed = spec.follow.any(fn(edge) {
        edge.child == table.name && edge.foreign_key == index
      })
      let parents : Map[String, Bool] = Map([])
      let mut linked_rows = 0
      let mut nullable_rows = 0
      let mut traversed_downward = 0
      for _, row in rows[table.name] {
        if row_key(row, fk.columns) is Some(key) {
          linked_rows += 1
          parents[key] = true
          if followed && paths[fk.parent][key].expanding {
            traversed_downward += 1
          }
        } else {
          nullable_rows += 1
        }
      }
      relationships.push({
        child: table.name,
        parent: fk.parent,
        columns: fk.columns,
        references: fk.references,
        linked_rows,
        nullable_rows,
        distinct_parents: parents.length(),
        traversed_downward,
      })
    }
  }
  { tables, relationships, total, }
}
