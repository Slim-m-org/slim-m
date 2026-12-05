-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Sealed blobs the running data key did not seal (docs/research/sealed-transport-plan-2026-12.md 3.9).
--
-- A start with SLIMM_DATA_KEY_ALLOW_NEW=1 and a key that cannot open the sealed blobs moves
-- their `sealed_blobs` rows here instead of dropping them. Their files stay on disk while the
-- attachment does: the leak scan counts a row here as live, and a new upload of the same content
-- under the new key gets a row of its own rather than taking over this one. A later start with
-- the key that sealed them moves them back. Keyed by stored name, since one content may have
-- been sealed under several keys.
CREATE TABLE lost_sealed_blobs (
    stored_name   TEXT    PRIMARY KEY,
    sha256        BLOB    NOT NULL CHECK (length(sha256) = 32),
    suffix        TEXT    NOT NULL CHECK (suffix IN ('', '.orig')),
    stored_size   INTEGER NOT NULL CHECK (stored_size >= 0),
    stored_sha256 BLOB    NOT NULL CHECK (length(stored_sha256) = 32),
    lost_at       INTEGER NOT NULL
) WITHOUT ROWID;
