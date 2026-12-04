-- SPDX-License-Identifier: AGPL-3.0-only
-- Where each sealed content blob lives on disk (docs/research/sealed-transport-plan-2026-12.md 3.8).
--
-- A sealed attachment or kept original is stored under an HMAC of its sha256 that only the data
-- key can compute, so this table is how the backup, the restore and the drill find it without
-- the key: by name, ciphertext size and ciphertext sha256. A blob with no row here is plain,
-- under its sha256 name. `suffix` is '' for an attachment and '.orig' for a kept original.
--
-- The server writes a row after the sealed file is in place and before any plain copy goes, and
-- drops it with the file, so a backup taken at any moment finds every blob a row names.
--
-- This is the blob-format marker and a rollback floor: a binary from before it refuses to start
-- on a database that has applied it ("migration 229 was previously applied but is missing"), so
-- it can never write plaintext under old names beside sealed blobs it cannot read.
CREATE TABLE sealed_blobs (
    sha256        BLOB    NOT NULL CHECK (length(sha256) = 32),
    suffix        TEXT    NOT NULL CHECK (suffix IN ('', '.orig')),
    stored_name   TEXT    NOT NULL UNIQUE,
    stored_size   INTEGER NOT NULL CHECK (stored_size >= 0),
    stored_sha256 BLOB    NOT NULL CHECK (length(stored_sha256) = 32),
    PRIMARY KEY (sha256, suffix)
) WITHOUT ROWID;
