-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The key a server got for itself from a push relay, one for each relay it was ever pointed at
-- (decision 0168). `sealed_key` is sealed with the data key, and null until the relay gave one.
CREATE TABLE push_relay_keys (
    relay_url   TEXT PRIMARY KEY,
    sealed_key  TEXT,
    -- Tries since the last key, which the pauses between them grow with.
    tries       INTEGER NOT NULL DEFAULT 0 CHECK (tries >= 0),
    -- No request for a key before this, however often the server starts.
    next_try_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
