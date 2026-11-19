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
  foreign_key : Int32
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
  version : Int32
  schema : String
  tables : Array[Table]
  roots : Array[Root]
  follow : Array[Follow]
  masks : Array[Mask]
  max_rows : Int32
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

///|
pub extend ForeignKey with @json.FromJson::{from_json}

///|
pub extend ForeignKey with @json.ToJson::{to_json}

///|
pub extend Table with @json.FromJson::{from_json}

///|
pub extend Table with @json.ToJson::{to_json}

///|
pub extend Root with @json.FromJson::{from_json}

///|
pub extend Root with @json.ToJson::{to_json}

///|
pub extend Follow with @json.FromJson::{from_json}

///|
pub extend Follow with @json.ToJson::{to_json}

///|
pub extend Mask with @json.FromJson::{from_json}

///|
pub extend Mask with @json.ToJson::{to_json}

///|
pub extend Spec with @json.FromJson::{from_json}

///|
pub extend Spec with @json.ToJson::{to_json}

///|
pub extend Dataset with @json.FromJson::{from_json}

///|
pub extend Dataset with @json.ToJson::{to_json}
