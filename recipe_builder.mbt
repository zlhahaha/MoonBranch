///|
#derive(FromJson, ToJson)
pub(all) struct ScopeTable {
  name : String
  columns : Array[String]
}

///|
#derive(FromJson, ToJson)
pub(all) struct ScopeEdge {
  child : String
  constraint : String
}

///|
#derive(FromJson, ToJson)
pub(all) struct RecipeScope {
  tables : Array[ScopeTable]
  roots : Array[Root]
  follow : Array[ScopeEdge]
  masks : Array[Mask]
  max_rows : Int32
}

///|
pub extend ScopeTable with @json.FromJson::{from_json}

///|
pub extend ScopeTable with @json.ToJson::{to_json}

///|
pub extend ScopeEdge with @json.FromJson::{from_json}

///|
pub extend ScopeEdge with @json.ToJson::{to_json}

///|
pub extend RecipeScope with @json.FromJson::{from_json}

///|
pub extend RecipeScope with @json.ToJson::{to_json}

///|
fn catalog_index(
  catalog : Catalog,
) -> Map[String, CatalogTable] raise BranchError {
  let index : Map[String, CatalogTable] = Map([])
  require(valid_name(catalog.schema), "invalid catalog schema")
  for table in catalog.tables {
    require(
      !index.contains(table.name),
      "duplicate catalog relation: \{table.name}",
    )
    index[table.name] = table
  }
  index
}

///|
fn columns_index(
  table : CatalogTable,
) -> Map[String, CatalogColumn] raise BranchError {
  let index : Map[String, CatalogColumn] = Map([])
  for col in table.columns {
    require(
      !index.contains(col.name),
      "duplicate catalog column: \{table.name}.\{col.name}",
    )
    index[col.name] = col
  }
  index
}

///|
fn scope_table(
  requested : ScopeTable,
  catalog : Catalog,
  source : Map[String, CatalogTable],
  approved : Map[String, ScopeTable],
) -> Table raise BranchError {
  guard source.get(requested.name) is Some(found) else {
    raise Invalid("table not found in catalog: \{requested.name}")
  }
  require(
    found.eligible,
    "catalog table is outside capture scope: \{found.name}",
  )
  require(
    !found.primary_key.is_empty(),
    "table has no primary key: \{found.name}",
  )
  let columns = columns_index(found)
  for col in requested.columns {
    guard columns.get(col) is Some(meta) else {
      raise Invalid("column not found in catalog: \{found.name}.\{col}")
    }
    require(
      !meta.generated && !meta.identity,
      "generated or identity column cannot be selected: \{found.name}.\{col}",
    )
  }
  let keys = found.primary_key.copy()
  let foreign_keys : Array[ForeignKey] = []
  for fk in found.foreign_keys {
    require(
      fk.validated && fk.match_simple,
      "foreign key is unvalidated or not MATCH SIMPLE: \{found.name}.\{fk.name}",
    )
    require(
      fk.parent_schema == catalog.schema,
      "cross-schema reference: \{found.name}.\{fk.name}",
    )
    require(
      approved.contains(fk.parent_table),
      "approve referenced table before capture: \{fk.parent_table}",
    )
    guard source.get(fk.parent_table) is Some(parent) else {
      raise Invalid("referenced table missing from catalog: \{fk.parent_table}")
    }
    require(
      fk.references == parent.primary_key,
      "foreign key does not reference declared primary key order: \{found.name}.\{fk.name}",
    )
    keys.append(fk.columns)
    foreign_keys.push({
      columns: fk.columns,
      parent: fk.parent_table,
      references: fk.references,
    })
  }
  for key in keys {
    guard columns.get(key) is Some(meta) else {
      raise Invalid("catalog has invalid key column: \{found.name}.\{key}")
    }
    require(
      meta.supported_key,
      "unsupported key type or collation: \{found.name}.\{key}",
    )
    require(
      requested.columns.contains(key),
      "approve key column before capture: \{found.name}.\{key}",
    )
  }
  {
    name: found.name,
    columns: requested.columns,
    key: found.primary_key,
    foreign_keys,
  }
}

///|
/// Infer keys from metadata, but never widen the approved column or row scope.
pub fn build_recipe(
  catalog : Catalog,
  scope : RecipeScope,
) -> Spec raise BranchError {
  let source = catalog_index(catalog)
  let approved : Map[String, ScopeTable] = Map([])
  for requested in scope.tables {
    require(
      !approved.contains(requested.name),
      "duplicate approved table: \{requested.name}",
    )
    approved[requested.name] = requested
  }
  let tables : Array[Table] = []
  for requested in scope.tables {
    tables.push(scope_table(requested, catalog, source, approved))
  }
  let follow : Array[Follow] = []
  let seen : Map[(String, String), Bool] = Map([])
  for edge in scope.follow {
    let id = (edge.child, edge.constraint)
    require(
      !seen.contains(id),
      "duplicate follow constraint: \{edge.child}.\{edge.constraint}",
    )
    seen[id] = true
    require(
      approved.contains(edge.child),
      "follow child must be approved: \{edge.child}",
    )
    let mut index = -1
    let mut parent = ""
    for i, fk in source[edge.child].foreign_keys {
      if fk.name == edge.constraint {
        require(
          index == -1,
          "ambiguous constraint name: \{edge.child}.\{edge.constraint}",
        )
        index = i
        parent = fk.parent_table
      }
    }
    require(
      index >= 0,
      "catalog constraint was not found: \{edge.child}.\{edge.constraint}",
    )
    follow.push({ from: parent, child: edge.child, foreign_key: index, })
  }
  let spec = {
    version: 1,
    schema: catalog.schema,
    tables,
    roots: scope.roots,
    follow,
    masks: scope.masks,
    max_rows: scope.max_rows,
  }
  validate(spec)
  spec
}
