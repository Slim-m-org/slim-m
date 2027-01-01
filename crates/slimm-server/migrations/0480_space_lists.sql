-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The list of Spaces a person asked the official one to remember (decision 0174), sealed by their app.
-- The server holds no key: it stores the bytes, hands them back to the same account and
-- never looks inside. No row means the person did not ask, which is how everybody starts.
-- `revision` goes up with every write, so a write made from an older copy can be refused.
-- `proof_hash` is the SHA-256 of a word only a device holding the key can make, for reading it back.
CREATE TABLE space_lists (
    user_id    BLOB NOT NULL PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    sealed     BLOB NOT NULL CHECK (length(sealed) BETWEEN 1 AND 32768),
    proof_hash BLOB NOT NULL CHECK (length(proof_hash) = 32),
    revision   INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
