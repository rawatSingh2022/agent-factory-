-- Table 3: comments
-- Blog comment thread stored against a post.

CREATE TABLE comments (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    post_id BIGINT NOT NULL,
    parent_comment_id BIGINT,
    author_name VARCHAR(100) NOT NULL,
    author_email VARCHAR(255),
    body TEXT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'pending',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT comments_status_check CHECK (status IN ('pending', 'approved', 'spam', 'deleted')),
    CONSTRAINT comments_parent_comment_fk FOREIGN KEY (parent_comment_id) REFERENCES comments (id) ON DELETE SET NULL
);

CREATE INDEX comments_post_id_idx ON comments (post_id);
CREATE INDEX comments_parent_comment_id_idx ON comments (parent_comment_id);
CREATE INDEX comments_created_at_idx ON comments (created_at DESC);
