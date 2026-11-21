///|
#derive(FromJson, ToJson)
pub(all) struct CsvTable {
  table : String
  content : String
}

///|
pub extend CsvTable with @json.FromJson::{from_json}

///|
pub extend CsvTable with @json.ToJson::{to_json}

///|
priv struct CsvCell {
  text : String
  quoted : Bool
}

///|
priv enum CsvPhase {
  CellStart
  UnquotedCell
  QuotedCell
  AfterQuote
}

///|
fn finish_cell(
  row : Array[CsvCell],
  cell : StringBuilder,
  quoted : Bool,
) -> StringBuilder {
  row.push({ text: cell.to_string(), quoted, })
  StringBuilder()
}

///|
// RFC 4180-style quoting, with LF or CRLF record separators. Quoted
// fields preserve literal CR, LF, delimiters, and the null sentinel.
fn read_csv(
  csv : String,
  max_records : Int32,
  max_columns : Int32,
) -> Array[Array[CsvCell]] raise BranchError {
  let mut cell = StringBuilder()
  let mut row : Array[CsvCell] = []
  let records : Array[Array[CsvCell]] = []
  let mut phase = CellStart
  let mut skip_lf = false
  let mut need_lf = false
  for char in csv {
    if skip_lf {
      skip_lf = false
      require(char == '\n', "bare carriage return between CSV records")
      need_lf = false
      continue
    }
    if phase is QuotedCell {
      if char == '"' {
        phase = AfterQuote
      } else {
        cell.write_char(char)
      }
      continue
    }
    if phase is AfterQuote && char == '"' {
      cell.write_char('"')
      phase = QuotedCell
      continue
    }
    if char == ',' || char == '\r' || char == '\n' {
      let quoted = phase is AfterQuote
      cell = finish_cell(row, cell, quoted)
      require(row.length() <= max_columns, "too many CSV columns")
      phase = CellStart
      if char != ',' {
        require(records.length() < max_records, "CSV exceeds record budget")
        records.push(row)
        row = []
      }
      if char == '\r' {
        skip_lf = true
        need_lf = true
      }
      continue
    }
    match phase {
      CellStart =>
        if char == '"' {
          phase = QuotedCell
        } else {
          cell.write_char(char)
          phase = UnquotedCell
        }
      UnquotedCell => {
        require(char != '"', "quote in unquoted CSV cell")
        cell.write_char(char)
      }
      AfterQuote =>
        raise Invalid("unexpected characters after a quoted CSV cell")
      QuotedCell => ()
    }
  }
  require(!need_lf, "truncated CSV record separator")
  require(!(phase is QuotedCell), "unterminated CSV quote")
  if !row.is_empty() || !(phase is CellStart) {
    ignore(finish_cell(row, cell, phase is AfterQuote))
    require(row.length() <= max_columns, "too many CSV columns")
    require(records.length() < max_records, "CSV exceeds record budget")
    records.push(row)
  }
  records
}

///|
fn csv_quote(value : String) -> String {
  "\"\{value.replace_all(old="\"", new="\"\"")}\""
}

///|
fn csv_value(value : Json) -> String {
  match value {
    String(text) => csv_quote(text)
    _ => "\\N"
  }
}

///|
/// Export deterministic, lossless CSV without conflating SQL null and empty
/// text. The output is test data; spreadsheet formula interpretation is not
/// part of this interchange format.
pub fn export_csv(
  spec : Spec,
  data : Dataset,
) -> Array[CsvTable] raise BranchError {
  verify_branch(spec, data)
  let output : Array[CsvTable] = []
  for table in spec.tables {
    let content = StringBuilder()
    content.write_string(table.columns.map(csv_quote).join(","))
    content.write_char('\n')
    for row in data.tables[table.name] {
      content.write_string(
        table.columns.map(fn(col) { csv_value(row[col]) }).join(","),
      )
      content.write_char('\n')
    }
    output.push({ table: table.name, content: content.to_string(), })
  }
  output
}

///|
fn csv_to_row(
  record : Array[CsvCell],
  columns : Array[String],
) -> Map[String, Json] raise BranchError {
  require(
    record.length() == columns.length(),
    "CSV record does not match its header",
  )
  let row : Map[String, Json] = Map([])
  for i, cell in record {
    let value = if !cell.quoted && cell.text == "\\N" {
      Json::null()
    } else {
      Json::string(cell.text)
    }
    require(safe_input(value), "CSV cell contains unsupported null byte")
    row[columns[i]] = value
  }
  row
}

///|
/// Import a complete set of table files under an existing recipe. Reject
/// extra rows and incorrect masks, rather than silently trimming input.
pub fn import_csv(
  spec : Spec,
  files : Array[CsvTable],
) -> Dataset raise BranchError {
  validate(spec)
  let inputs : Map[String, String] = Map([])
  require(
    files.length() == spec.tables.length(),
    "CSV table set differs from recipe",
  )
  for file in files {
    require(!inputs.contains(file.table), "duplicate CSV table")
    inputs[file.table] = file.content
  }
  let values : Map[String, Array[Map[String, Json]]] = Map([])
  let mut remaining = spec.max_rows
  for table in spec.tables {
    guard inputs.get(table.name) is Some(content) else {
      raise Invalid("missing CSV table: \{table.name}")
    }
    let limit = if remaining == 2147483647 { remaining } else { remaining + 1 }
    let records = read_csv(content, limit, table.columns.length())
    require(!records.is_empty(), "CSV header is required")
    let header = records[0].map(fn(cell) { cell.text })
    require(
      header == table.columns,
      "CSV headers must match the selected columns in recipe order",
    )
    let rows : Array[Map[String, Json]] = []
    for i = 1; i < records.length(); i = i + 1 {
      rows.push(csv_to_row(records[i], header))
    }
    remaining -= rows.length()
    values[table.name] = rows
  }
  let dat = { tables: values, }
  let sorted = canonical_dataset(spec, index_rows(spec, dat))
  verify_branch(spec, sorted)
  sorted
}
