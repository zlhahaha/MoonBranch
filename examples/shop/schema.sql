CREATE SCHEMA shop;

CREATE TABLE shop.customers (
    id bigint PRIMARY KEY,
    email text NOT NULL,
    contact_note text
);

CREATE TABLE shop.orders (
    tenant text,
    id bigint,
    customer_id bigint NOT NULL REFERENCES shop.customers,
    metadata jsonb NOT NULL,
    PRIMARY KEY (tenant, id)
);

CREATE TABLE shop.items (
    id bigint PRIMARY KEY,
    tenant text NOT NULL,
    order_id bigint NOT NULL,
    sku text NOT NULL,
    FOREIGN KEY (tenant, order_id) REFERENCES shop.orders
);
