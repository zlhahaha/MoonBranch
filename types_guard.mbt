///|
#derive(ToJson)
pub(all) struct TypeCompatibility {
  compatible : Bool
  findings : Array[Finding]
}

///|
pub extend TypeCompatibility with @json.ToJson::{to_json}

///|
fn split_modifiers(type_name : String, prefix : String) -> Array[String]? {
  guard type_name.strip_prefix(prefix) is Some(suffix) else { return None }
  guard suffix.strip_suffix(")") is Some(arguments) else { return None }
  Some(arguments.split(",").map(fn(word) { word.trim().to_owned() }).collect())
}

///|
fn length_bound(type_name : String) -> Int32? {
  match split_modifiers(type_name, "character varying(") {
    Some([size]) =>
      try @string.parse_int(size) catch {
        _ => None
      } noraise {
        n => Some(n)
      }
    _ => None
  }
}

///|
fn numeric_shape(type_name : String) -> (Int32, Int32)? {
  match split_modifiers(type_name, "numeric(") {
    Some([p, s]) =>
      Some((@string.parse_int(p), @string.parse_int(s))) catch {
        _ => None
      }
    _ => None
  }
}

///|
fn guaranteed_widening(before : String, after : String) -> Bool {
  if before == after || is_builtin_widening(before, after) {
    return true
  }
  if (after == "text" || after == "character varying") &&
    (
      before == "text" ||
      before == "character varying" ||
      length_bound(before) is Some(_)
    ) {
    return true
  }
  if length_bound(before) is Some(a) && length_bound(after) is Some(b) {
    return b >= a
  }
  if numeric_shape(before) is Some((precision, scale)) {
    if after == "numeric" {
      return true
    }
    if numeric_shape(after) is Some((p, s)) {
      return s >= scale && p - s >= precision - scale
    }
  }
  false
}

///|
fn check_target_value(
  table : Table,
  column : CatalogColumn,
  cell : Json,
) -> String? {
  match cell {
    Null => if column.nullable { None } else { Some("target-null") }
    String(text) => {
      if length_bound(column.type_name) is Some(n) {
        if text.iter().count() > n {
          return Some("target-text-overflow")
        }
      }
      let key = table.key.contains(column.name) ||
        table.foreign_keys.any(fn(fk) { fk.columns.contains(column.name) })
      if key &&
        (
          column.type_name == "smallint" ||
          column.type_name == "integer" ||
          column.type_name == "bigint"
        ) {
        let value = Some(@string.parse_int64(text)) catch { _ => None }
        guard value is Some(number) else {
          return Some("target-integer-syntax")
        }
        if column.type_name == "smallint" &&
          (number < -32768L || number > 32767L) {
          return Some("target-integer-overflow")
        }
        if column.type_name == "integer" &&
          (number < -2147483648L || number > 2147483647L) {
          return Some("target-integer-overflow")
        }
      }
      None
    }
    _ => Some("target-value-encoding")
  }
}

///|
/// Classify metadata-only type drift and check stored values for known
/// narrowing and nullability pitfalls. The result is not a PostgreSQL cast
/// oracle: unmodeled conversions still require actual rehearsal.
pub fn guard_target_types(
  spec : Spec,
  data : Dataset,
  source : Catalog,
  target : Catalog,
) -> TypeCompatibility raise BranchError {
  verify_branch(spec, data)
  require(
    source.schema == spec.schema && target.schema == spec.schema,
    "catalogs must match recipe schema",
  )
  let before = catalog_index(source)
  let after = catalog_index(target)
  let findings = preflight(spec, target, target=true).findings
  for table in spec.tables {
    guard before.get(table.name) is Some(src) &&
      after.get(table.name) is Some(dst) else {
      continue
    }
    let previous = columns_index(src)
    let next = columns_index(dst)
    for col in table.columns {
      guard next.get(col) is Some(column) else { continue }
      if previous.get(col) is Some(original) &&
        !guaranteed_widening(original.type_name, column.type_name) {
        issue(
          findings,
          "warning",
          "type-rehearsal-required",
          table.name,
          "conversion from \{original.type_name} to \{column.type_name} requires PostgreSQL validation",
          column=col,
        )
      }
      let failures : Map[String, Int32] = Map([])
      for row in data.tables[table.name] {
        if check_target_value(table, column, row[col]) is Some(code) {
          failures[code] = failures.get(code).unwrap_or(0) + 1
        }
      }
      let codes = failures.keys().collect()
      codes.sort()
      for code in codes {
        issue(
          findings,
          "error",
          code,
          table.name,
          "\{failures[code]} stored values incompatible with target column",
          column=col,
        )
      }
    }
  }
  { compatible: !findings.any(fn(f) { f.level == "error" }), findings, }
}
