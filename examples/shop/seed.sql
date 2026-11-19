INSERT INTO shop.customers VALUES
    (9223372036854775806, 'private-amy@example.test', 'private note'),
    (9223372036854775807, 'private-bo@example.test', NULL);

INSERT INTO shop.orders VALUES
    ('eu', 42, 9223372036854775806, '{"gift": true}'),
    ('us', 42, 9223372036854775806, '{"gift": false}'),
    ('eu', 43, 9223372036854775807, '{}');

INSERT INTO shop.items VALUES
    (12, 'eu', 42, E'multi\nline\\SKU'),
    (11, 'eu', 42, 'Alice''s 茶'),
    (13, 'us', 42, 'not-in-branch'),
    (14, 'eu', 43, 'not-in-branch');
