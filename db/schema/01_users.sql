-- 01_users.sql
-- Defines the `users` table: the account record that owns orders and reviews.
--
-- Dialect: written to run on SQLite, PostgreSQL, and MySQL 8+ without changes.
--   * TEXT with a PRIMARY KEY is a valid identifier type on all three engines.
--   * TIMESTAMP ... DEFAULT provides a portable creation timestamp.
--   * The UNIQUE constraint on email is declared inline so it is enforced on
--     every engine regardless of whether it supports ALTER TABLE ... ADD CONSTRAINT.

CREATE TABLE users (
    user_id            TEXT       NOT NULL,
    email              TEXT       NOT NULL,
    display_name       TEXT       NOT NULL,
    password_hash      TEXT       NOT NULL,
    is_active          INTEGER    NOT NULL DEFAULT 1,
    created_at         TIMESTAMP  NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at         TIMESTAMP  NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT pk_users PRIMARY KEY (user_id),
    CONSTRAINT uq_users_email UNIQUE (email),
    CONSTRAINT ck_users_is_active CHECK (is_active IN (0, 1))
);

-- Covers the uniqueness lookup path (login by email) even on engines that do
-- not auto-create an index for a UNIQUE constraint.
CREATE INDEX idx_users_email ON users (email);
