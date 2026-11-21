///|
extern "js" fn node_read() -> String =
  #|() => process.getBuiltinModule('fs').readFileSync(0, 'utf8')

///|
extern "js" fn node_command() -> String =
  #|() => process.argv[2] ?? ''

///|
extern "js" fn node_error(message : String) -> Unit =
  #|(message) => { process.stderr.write(message + '\n'); process.exitCode = 1; }

///|
fn dispatch(operation : String, input : String) -> String raise {
  let json = @json.parse(input)
  guard json is Object(fields) && fields.get("spec") is Some(spec_json) else {
    raise @branch.Invalid("missing recipe")
  }
  let spec : @branch.Spec = @json.from_json(spec_json)
  if operation == "capture-sql" {
    return @branch.capture_sql(spec)
  }
  if operation == "indexed-capture-sql" {
    return @branch.indexed_capture_sql(spec)
  }
  guard fields.get("data") is Some(data_json) else {
    raise @branch.Invalid("missing data")
  }
  let data : @branch.Dataset = @json.from_json(data_json)
  match operation {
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
