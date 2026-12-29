CREATE TABLE posts (
    id            BIGINT       NOT NULL GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    author_id     BIGINT       NOT NULL,
    title         VARCHAR(200) NOT NULL,
    slug          VARCHAR(220) NOT NULL,
    body          TEXT         NOT NULL,
    status        VARCHAR(20)  NOT NULL DEFAULT 'draft',
    published_at  TIMESTAMPTZ,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT now(),

    CONSTRAINT posts_slug_unique UNIQUE (slug),
    CONSTRAINT posts_author_fk FOREIGN KEY (author_id) REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT posts_status_check CHECK (status IN ('draft', 'published', 'archived'))
);

CREATE INDEX posts_author_id_idx ON posts (author_id);
CREATE INDEX posts_published_at_idx ON posts (published_at) WHERE status = 'published';
