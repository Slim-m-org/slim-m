-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Stored files that a smaller one took the place of (decision 0180).
--
-- `full_size` is the size before that, and 0 for a file as it was sent. Above 0 the file is
-- stored as '<sha256>.small'; `size` and `content_type` always describe the stored file.
-- `small_sha256` is the digest of that file, whose name says nothing of its bytes, for the backup.
-- `looked_at` is the newest step that looked at the file: 1 for pictures.
ALTER TABLE attachments ADD COLUMN full_size INTEGER NOT NULL DEFAULT 0 CHECK (full_size >= 0);
ALTER TABLE attachments ADD COLUMN small_sha256 BLOB NULL CHECK (length(small_sha256) = 32);
-- `is_copied`: every message with it came with a copied server, as of the last look at that.
ALTER TABLE attachments ADD COLUMN looked_at INTEGER NOT NULL DEFAULT 0 CHECK (looked_at >= 0);
ALTER TABLE attachments ADD COLUMN is_copied INTEGER NOT NULL DEFAULT 0 CHECK (is_copied IN (0, 1));

-- The one check or pass over the stored files, where it is and what it did.
CREATE TABLE make_smaller (
    id            INTEGER PRIMARY KEY CHECK (id = 1),
    state         TEXT    NOT NULL
                  CHECK (state IN ('checking', 'stopped', 'checked', 'running', 'paused', 'done')),
    scope         TEXT    NOT NULL CHECK (scope IN ('all', 'copied')),
    -- Counts the starts, so that whoever worked for an earlier one stops.
    turn          INTEGER NOT NULL,
    step          INTEGER NOT NULL,
    -- What a check found, as JSON.
    found         TEXT    NULL,
    -- The sha256 the pass goes on after.
    position      BLOB    NOT NULL,
    total         INTEGER NOT NULL,
    looked        INTEGER NOT NULL,
    made          INTEGER NOT NULL,
    bytes_before  INTEGER NOT NULL,
    bytes_after   INTEGER NOT NULL
) STRICT;

-- Pictures that are being made smaller right now, and in how many runs of the server each was.
CREATE TABLE smaller_tries (
    sha256 BLOB    PRIMARY KEY CHECK (length(sha256) = 32),
    life   INTEGER NOT NULL,
    tries  INTEGER NOT NULL CHECK (tries > 0)
) STRICT, WITHOUT ROWID;

-- Both checks allowed two suffixes and SQLite cannot change a check, so the tables are made anew.
CREATE TABLE sealed_blobs_new (
    sha256        BLOB    NOT NULL CHECK (length(sha256) = 32),
    suffix        TEXT    NOT NULL CHECK (suffix IN ('', '.orig', '.small')),
    stored_name   TEXT    NOT NULL UNIQUE,
    stored_size   INTEGER NOT NULL CHECK (stored_size >= 0),
    stored_sha256 BLOB    NOT NULL CHECK (length(stored_sha256) = 32),
    PRIMARY KEY (sha256, suffix)
) WITHOUT ROWID;
INSERT INTO sealed_blobs_new (sha256, suffix, stored_name, stored_size, stored_sha256)
    SELECT sha256, suffix, stored_name, stored_size, stored_sha256 FROM sealed_blobs;
DROP TABLE sealed_blobs;
ALTER TABLE sealed_blobs_new RENAME TO sealed_blobs;

CREATE TABLE lost_sealed_blobs_new (
    stored_name   TEXT    PRIMARY KEY,
    sha256        BLOB    NOT NULL CHECK (length(sha256) = 32),
    suffix        TEXT    NOT NULL CHECK (suffix IN ('', '.orig', '.small')),
    stored_size   INTEGER NOT NULL CHECK (stored_size >= 0),
    stored_sha256 BLOB    NOT NULL CHECK (length(stored_sha256) = 32),
    lost_at       INTEGER NOT NULL
) WITHOUT ROWID;
INSERT INTO lost_sealed_blobs_new (stored_name, sha256, suffix, stored_size, stored_sha256, lost_at)
    SELECT stored_name, sha256, suffix, stored_size, stored_sha256, lost_at FROM lost_sealed_blobs;
DROP TABLE lost_sealed_blobs;
ALTER TABLE lost_sealed_blobs_new RENAME TO lost_sealed_blobs;
