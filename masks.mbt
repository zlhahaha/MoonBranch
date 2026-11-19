///|
fn validate_masks(
  spec : Spec,
  tables : Map[String, Table],
) -> Unit raise BranchError {
  let seen : Map[(String, String), Bool] = Map([])
  for mask in spec.masks {
    guard tables.get(mask.table) is Some(table) else {
      raise Invalid("unknown mask table")
    }
    let location = (mask.table, mask.column)
    require(
      !seen.contains(location),
      "duplicate mask for \{mask.table}.\{mask.column}",
    )
    seen[location] = true
    require(
      table.columns.contains(mask.column),
      "unknown mask column in \{table.name}",
    )
    require(
      safe_input(mask.value),
      "mask must be PostgreSQL input text or null",
    )
    require(
      !table.key.contains(mask.column) &&
      !table.foreign_keys.any(fn(fk) { fk.columns.contains(mask.column) }),
      "mask cannot change a primary or foreign key: \{table.name}.\{mask.column}",
    )
  }
}

///|
fn safe_input(value : Json) -> Bool {
  match value {
    String(text) => !text.contains("\u0000")
    Null => true
    _ => false
  }
}

///|
fn mask_value(spec : Spec, table : String, col : String) -> Json? {
  for mask in spec.masks {
    if mask.table == table && mask.column == col {
      return Some(mask.value)
    }
  }
  None
}
