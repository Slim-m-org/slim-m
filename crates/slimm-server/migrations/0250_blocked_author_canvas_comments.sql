-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A deleted author's comments stay known to whoever blocked them, as their messages do.
CREATE TABLE blocked_author_canvas_comments (
    comment_id BLOB NOT NULL PRIMARY KEY REFERENCES canvas_comments(id) ON DELETE CASCADE,
    author_id  BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE
) STRICT, WITHOUT ROWID;
CREATE INDEX blocked_author_canvas_comments_author ON blocked_author_canvas_comments(author_id);
