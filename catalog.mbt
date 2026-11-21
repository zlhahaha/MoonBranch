///|
#derive(FromJson, ToJson)
pub(all) struct CatalogColumn {
  name : String
  type_name : String
  nullable : Bool
  has_default : Bool
  generated : Bool
  identity : Bool
  supported_key : Bool
}

///|
#derive(FromJson, ToJson)
pub(all) struct CatalogForeignKey {
  name : String
  columns : Array[String]
  parent_schema : String
  parent_table : String
  references : Array[String]
  validated : Bool
  match_simple : Bool
  deferrable : Bool
}

///|
#derive(FromJson, ToJson)
pub(all) struct CatalogIndex {
  columns : Array[String]
  usable : Bool
}

///|
#derive(FromJson, ToJson)
pub(all) struct CatalogTable {
  name : String
  columns : Array[CatalogColumn]
  primary_key : Array[String]
  foreign_keys : Array[CatalogForeignKey]
  indexes : Array[CatalogIndex]
  eligible : Bool
  has_triggers : Bool
}

///|
#derive(FromJson, ToJson)
pub(all) struct Catalog {
  schema : String
  tables : Array[CatalogTable]
}

///|
pub extend CatalogColumn with @json.FromJson::{from_json}

///|
pub extend CatalogColumn with @json.ToJson::{to_json}

///|
pub extend CatalogForeignKey with @json.FromJson::{from_json}

///|
pub extend CatalogForeignKey with @json.ToJson::{to_json}

///|
pub extend CatalogIndex with @json.FromJson::{from_json}

///|
pub extend CatalogIndex with @json.ToJson::{to_json}

///|
pub extend CatalogTable with @json.FromJson::{from_json}

///|
pub extend CatalogTable with @json.ToJson::{to_json}

///|
pub extend Catalog with @json.FromJson::{from_json}

///|
pub extend Catalog with @json.ToJson::{to_json}

///|
pub fn parse_catalog(text : String) -> Catalog raise {
  @json.from_json(@json.parse(text))
}

///|
/// Read metadata without selecting any user table data. Keep ordering stable
/// independently of catalog OIDs so the output can be diffed between servers.
pub fn inspect_catalog_sql(schema : String) -> String raise BranchError {
  require(valid_name(schema), "invalid schema identifier")
  let requested = literal(schema)
  let existence = assert_sql(
    "EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = \{requested})",
    "requested schema does not exist",
  )
  let query =
    $|WITH relations AS MATERIALIZED (
    $|  SELECT t.* FROM pg_class t JOIN pg_namespace s ON s.oid=t.relnamespace
    $|  WHERE s.nspname=\{requested} AND t.relkind IN ('r','p','f')
    $|), column_info AS (
    $|  SELECT a.attrelid, json_agg(json_build_object(
    $|    'name', a.attname, 'type_name', format_type(a.atttypid,a.atttypmod),
    $|    'nullable', NOT a.attnotnull, 'has_default', a.atthasdef,
    $|    'generated', a.attgenerated <> '', 'identity', a.attidentity <> '',
    $|    'supported_key', a.atttypid IN (20,21,23,25,1043,2950) AND COALESCE(coll.collisdeterministic,true)
    $|  ) ORDER BY a.attnum) AS value
    $|  FROM pg_attribute a JOIN relations t ON t.oid=a.attrelid
    $|  LEFT JOIN pg_collation coll ON coll.oid=a.attcollation
    $|  WHERE a.attnum > 0 AND NOT a.attisdropped GROUP BY a.attrelid
    $|), constraints AS MATERIALIZED (
    $|  SELECT c.*,
    $|    (SELECT json_agg(a.attname ORDER BY k.ord) FROM unnest(c.conkey) WITH ORDINALITY k(num,ord)
    $|     JOIN pg_attribute a ON a.attrelid=c.conrelid AND a.attnum=k.num) AS columns,
    $|    (SELECT json_agg(a.attname ORDER BY k.ord) FROM unnest(c.confkey) WITH ORDINALITY k(num,ord)
    $|     JOIN pg_attribute a ON a.attrelid=c.confrelid AND a.attnum=k.num) AS refs
    $|  FROM pg_constraint c JOIN relations t ON t.oid=c.conrelid WHERE c.contype IN ('p','f')
    $|), foreign_keys AS (
    $|  SELECT c.conrelid, json_agg(json_build_object(
    $|    'name', c.conname, 'columns', c.columns, 'parent_schema', n.nspname,
    $|    'parent_table', t.relname, 'references', c.refs, 'validated', c.convalidated,
    $|    'match_simple', c.confmatchtype='s', 'deferrable', c.condeferrable
    $|  ) ORDER BY c.conname COLLATE "C") AS value
    $|  FROM constraints c JOIN pg_class t ON t.oid=c.confrelid
    $|  JOIN pg_namespace n ON n.oid=t.relnamespace WHERE c.contype='f' GROUP BY c.conrelid
    $|), indexes AS (
    $|  SELECT i.indrelid, json_agg(json_build_object(
    $|    'columns', (SELECT json_agg(COALESCE(a.attname,'') ORDER BY k.ord)
    $|      FROM unnest(i.indkey) WITH ORDINALITY k(num,ord)
    $|      LEFT JOIN pg_attribute a ON a.attrelid=i.indrelid AND a.attnum=k.num
    $|      WHERE k.ord <= i.indnkeyatts),
    $|    'usable', i.indisvalid AND i.indisready AND i.indpred IS NULL AND am.amname='btree'
    $|  ) ORDER BY idx.relname COLLATE "C") AS value
    $|  FROM pg_index i JOIN relations t ON t.oid=i.indrelid
    $|  JOIN pg_class idx ON idx.oid=i.indexrelid JOIN pg_am am ON am.oid=idx.relam GROUP BY i.indrelid
    $|)
    $|SELECT json_build_object('schema', \{requested}, 'tables', COALESCE(json_agg(json_build_object(
    $|  'name', t.relname, 'columns', COALESCE(a.value,'[]'),
    $|  'primary_key', COALESCE(p.columns,'[]'), 'foreign_keys', COALESCE(f.value,'[]'),
    $|  'indexes', COALESCE(i.value,'[]'),
    $|  'eligible', t.relkind='r' AND NOT t.relispartition AND NOT t.relhassubclass AND NOT t.relrowsecurity,
    $|  'has_triggers', EXISTS (SELECT 1 FROM pg_trigger g WHERE g.tgrelid=t.oid AND NOT g.tgisinternal AND g.tgenabled <> 'D')
    $|) ORDER BY t.relname COLLATE "C"),'[]')) FROM relations t
    $|LEFT JOIN column_info a ON a.attrelid=t.oid
    $|LEFT JOIN constraints p ON p.conrelid=t.oid AND p.contype='p'
    $|LEFT JOIN foreign_keys f ON f.conrelid=t.oid LEFT JOIN indexes i ON i.indrelid=t.oid;
  "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;\n\{pg_settings}\{existence}\{query}\nCOMMIT;\n"
}
