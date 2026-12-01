-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- One flat comment thread per canvas object (decision 0146). Current state, not op history, so
-- like canvas_object_locks it is its own table and rides the canvas_state version stream.
-- A soft-deleted object keeps its comments and gets them back on restore; a purge cascades.
CREATE TABLE canvas_comments (
    id         BLOB PRIMARY KEY,
    channel_id BLOB NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
    object_id  BLOB NOT NULL REFERENCES canvas_objects(id) ON DELETE CASCADE,
    author_id  BLOB REFERENCES users(id) ON DELETE SET NULL,
    body       TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    edited_at  INTEGER,
    deleted_at INTEGER
) STRICT, WITHOUT ROWID;

CREATE INDEX canvas_comments_object ON canvas_comments(object_id, id);
CREATE INDEX canvas_comments_channel ON canvas_comments(channel_id);
CREATE INDEX canvas_comments_author ON canvas_comments(author_id) WHERE author_id IS NOT NULL;

-- Who a comment mentioned when it was written or last edited, after the block and view rules.
CREATE TABLE canvas_comment_mentions (
    comment_id BLOB NOT NULL REFERENCES canvas_comments(id) ON DELETE CASCADE,
    user_id    BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    PRIMARY KEY (comment_id, user_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX canvas_comment_mentions_user ON canvas_comment_mentions(user_id);

-- A row means the object's thread is resolved; a new comment reopens it by deleting the row.
CREATE TABLE canvas_comment_resolutions (
    object_id   BLOB PRIMARY KEY REFERENCES canvas_objects(id) ON DELETE CASCADE,
    channel_id  BLOB NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
    resolved_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
