-- db/schema/02_products.sql
-- Defines the products catalog table. Dialect: PostgreSQL.

CREATE TABLE products (
    id              BIGINT           GENERATED ALWAYS AS IDENTITY,
    sku             VARCHAR(64)      NOT NULL,
    name            VARCHAR(255)     NOT NULL,
    description     TEXT             NULL,
    price           NUMERIC(12, 2)   NOT NULL,
    currency        CHAR(3)          NOT NULL,
    stock_quantity  INTEGER          NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at      TIMESTAMPTZ      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT products_pkey PRIMARY KEY (id),
    CONSTRAINT products_sku_key UNIQUE (sku),
    CONSTRAINT products_price_non_negative CHECK (price >= 0),
    CONSTRAINT products_stock_non_negative CHECK (stock_quantity >= 0),
    CONSTRAINT products_currency_length CHECK (LENGTH(currency) = 3)
);

CREATE INDEX idx_products_name ON products (name);
