-- SPDX-License-Identifier: AGPL-3.0-only
-- What a module's web app remembers for one member (decision 0149), such as a game's mouse sensitivity.
-- One small opaque JSON value per member and module: the server hands it back to that member's own page only.
CREATE TABLE web_app_saves (
    module_id  TEXT NOT NULL REFERENCES installed_modules(id) ON DELETE CASCADE,
    user_id    BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    value      TEXT NOT NULL CHECK (length(CAST(value AS BLOB)) <= 2048),
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (module_id, user_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX web_app_saves_user ON web_app_saves(user_id);
