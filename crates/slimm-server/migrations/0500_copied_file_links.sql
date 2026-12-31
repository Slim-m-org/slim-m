-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Links to files in Discord's own store run out, so the file is copied and hung on the message.
ALTER TABLE discord_import_files ADD COLUMN is_link INTEGER NOT NULL DEFAULT 0 CHECK (is_link IN (0, 1));

-- Which bytes a file of Discord's is, by its number and its whole path there, so that a link to one
-- that was copied already needs no second fetch. It keeps no bytes alive.
CREATE TABLE copied_files (
    snowflake INTEGER PRIMARY KEY,
    path      TEXT NOT NULL,
    sha256    BLOB NOT NULL REFERENCES attachments(sha256) ON DELETE CASCADE
) STRICT;
CREATE INDEX copied_files_bytes ON copied_files(sha256);
