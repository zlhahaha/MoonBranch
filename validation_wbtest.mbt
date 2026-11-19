///|
test "portable formats accept only safe PostgreSQL identifiers" {
  assert_true(valid_name("order_items_2"))
  assert_false(valid_name("2order"))
  assert_false(valid_name("order.items"))
  assert_false(valid_name("quoted\"name"))
  assert_false(valid_name("Üser"))
}
