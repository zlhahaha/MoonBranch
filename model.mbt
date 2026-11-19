///|
#derive(FromJson, ToJson)
pub(all) struct ForeignKey {
  columns : Array[String]
  parent : String
  references : Array[String]
}

///|
#derive(FromJson, ToJson)
pub(all) struct Table {
  name : String
  columns : Array[String]
  key : Array[String]
  foreign_keys : Array[ForeignKey]
}

///|
#derive(FromJson, ToJson)
pub(all) struct Root {
  table : String
  keys : Array[Array[Json]]
}

///|
#derive(FromJson, ToJson)
pub(all) struct Follow {
  from : String
  child : String
  foreign_key : Int
}

///|
#derive(FromJson, ToJson)
pub(all) struct Mask {
  table : String
  column : String
  value : Json
}

///|
#derive(FromJson, ToJson)
pub(all) struct Spec {
  version : Int
  schema : String
  tables : Array[Table]
  roots : Array[Root]
  follow : Array[Follow]
  masks : Array[Mask]
  max_rows : Int
}

///|
#derive(FromJson, ToJson)
pub(all) struct Dataset {
  tables : Map[String, Array[Map[String, Json]]]
}

///|
pub(all) suberror BranchError {
  Invalid(String)
}

///|
pub fn parse_spec(text : String) -> Spec raise {
  @json.from_json(@json.parse(text))
}

///|
pub fn parse_dataset(text : String) -> Dataset raise {
  @json.from_json(@json.parse(text))
}
