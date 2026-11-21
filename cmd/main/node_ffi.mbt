///|
extern "js" fn node_read() -> String =
  #|() => process.getBuiltinModule('fs').readFileSync(0, 'utf8')

///|
extern "js" fn node_command() -> String =
  #|() => process.argv[2] ?? ''

///|
extern "js" fn node_error(message : String) -> Unit =
  #|(message) => { process.stderr.write(message + '\n'); process.exitCode = 1; }
