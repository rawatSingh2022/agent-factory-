-- post_tags: join table linking blog posts to tags (many-to-many).
--
-- Scope: this file defines ONLY the post_tags table. It references the
-- `posts` and `tags` tables, which are defined in their own files:
--
--   tables/posts.sql
--   tables/tags.sql
--
-- Apply those files before this one.

CREATE TABLE post_tags (
    post_id     BIGINT       NOT NULL,
    tag_id      BIGINT       NOT NULL,
    created_at  TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT pk_post_tags PRIMARY KEY (post_id, tag_id),

    CONSTRAINT fk_post_tags_post
        FOREIGN KEY (post_id)
        REFERENCES posts (id)
        ON DELETE CASCADE
        ON UPDATE CASCADE,

    CONSTRAINT fk_post_tags_tag
        FOREIGN KEY (tag_id)
        REFERENCES tags (id)
        ON DELETE CASCADE
        ON UPDATE CASCADE
);

-- Reverse lookup: find every post that carries a given tag.
-- The primary key already covers (post_id, tag_id) lookups by post.
CREATE INDEX idx_post_tags_tag_id ON post_tags (tag_id);

-- Newest assignments first, useful for "recently tagged" views.
CREATE INDEX idx_post_tags_created_at ON post_tags (created_at DESC);
