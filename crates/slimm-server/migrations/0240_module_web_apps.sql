-- SPDX-License-Identifier: AGPL-3.0-only
-- A module's own web page (decision 0149): one self-contained HTML file, pinned by sha256 in the manifest and stored with the install.
-- A row apart from module_artifacts, so listing modules and the play list never read the bytes.
CREATE TABLE module_web_apps (
    module_id   TEXT PRIMARY KEY REFERENCES installed_modules(id) ON DELETE CASCADE,
    sha256      TEXT NOT NULL,
    title       TEXT NOT NULL,
    permission  TEXT,
    max_players INTEGER NOT NULL CHECK (max_players BETWEEN 1 AND 32),
    bytes       BLOB NOT NULL,
    stored_at   INTEGER NOT NULL
) STRICT;
