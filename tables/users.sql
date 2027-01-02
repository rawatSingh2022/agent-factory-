-- Table 1: users
-- Stores every account that can author posts and comments on the blog.

CREATE TABLE users (
    id              BIGINT       GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username        VARCHAR(30)  NOT NULL,
    email           VARCHAR(255) NOT NULL,
    display_name    VARCHAR(80),
    password_hash   TEXT         NOT NULL,
    bio             TEXT,
    avatar_url      TEXT,
    role            VARCHAR(20)  NOT NULL DEFAULT 'reader',
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    email_verified_at TIMESTAMPTZ,
    last_login_at   TIMESTAMPTZ,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT now(),

    CONSTRAINT users_username_unique UNIQUE (username),
    CONSTRAINT users_email_unique    UNIQUE (email),
    CONSTRAINT users_role_valid
        CHECK (role IN ('reader', 'author', 'editor', 'admin')),
    CONSTRAINT users_username_format
        CHECK (username ~ '^[a-z0-9_]{3,30}$')
);

CREATE INDEX users_email_idx     ON users (email);
CREATE INDEX users_role_idx      ON users (role);
CREATE INDEX users_created_at_idx ON users (created_at);
