-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What each profile picture file holds, so the backup can tell a changed file from a damaged one.
--
-- Avatars, profile banners, linked-account pictures and the space banner and icon live under a
-- fixed name in the avatars directory and are replaced in place, so neither the name nor the
-- shape of the file says whether its bytes are the ones the server wrote. The server records the
-- file each one is stored as (the fixed name, with `.sealed` once sealed), its size and its
-- sha256 once the file is in place, and drops the row with the file. A file written before this
-- table existed gets its row from the profile sweep.
CREATE TABLE profile_files (
    name          TEXT    PRIMARY KEY,
    stored_name   TEXT    NOT NULL UNIQUE CHECK (stored_name IN (name, name || '.sealed')),
    stored_size   INTEGER NOT NULL CHECK (stored_size >= 0),
    stored_sha256 BLOB    NOT NULL CHECK (length(stored_sha256) = 32)
) WITHOUT ROWID;
