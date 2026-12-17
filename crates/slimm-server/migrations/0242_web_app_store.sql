-- SPDX-License-Identifier: AGPL-3.0-only
-- A general key-value store for a module's web app (decision 0149): opaque JSON, always owned by the member whose page wrote it.
-- shared = 1 rows may be read by every member who can open the app; only their owner writes them.
CREATE TABLE web_app_store (
    id         INTEGER PRIMARY KEY,
    module_id  TEXT NOT NULL REFERENCES installed_modules(id) ON DELETE CASCADE,
    user_id    BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    shared     INTEGER NOT NULL CHECK (shared IN (0, 1)),
    key        TEXT NOT NULL CHECK (length(key) BETWEEN 1 AND 64),
    value      TEXT NOT NULL CHECK (length(CAST(value AS BLOB)) <= 2048),
    version    INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    UNIQUE (module_id, user_id, shared, key)
) STRICT;

CREATE INDEX web_app_store_shared ON web_app_store(module_id, key, id) WHERE shared = 1;
CREATE INDEX web_app_store_user ON web_app_store(user_id);

-- Whether the manifest asked for the shared half, which the admin approved with the page.
ALTER TABLE module_web_apps ADD COLUMN shared_data INTEGER NOT NULL DEFAULT 0 CHECK (shared_data IN (0, 1));
