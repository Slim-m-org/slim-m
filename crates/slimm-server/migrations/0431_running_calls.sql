-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What each running call is, so that a restart of the server changes no call (decision 0171).
-- A row goes when its call ends. No table ever holds a card or a key.
CREATE TABLE running_calls (
    channel_id BLOB PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
    -- Random, and new for each call; it is part of every card.
    call_id    BLOB NOT NULL CHECK (length(call_id) = 16),
    encrypted  INTEGER NOT NULL CHECK (encrypted IN (0, 1)),
    -- Why a normal call is one, for its people to be told; null for an encrypted one.
    reason     TEXT CHECK ((reason IS NULL) = (encrypted = 1))
) STRICT, WITHOUT ROWID;
