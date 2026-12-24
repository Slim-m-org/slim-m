-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Messages whose push the relay has not answered yet, so that a killed server sends it after its next start.
-- Written only while push is switched on. It holds no text: the push is made again from the message.
CREATE TABLE push_outbox (
    message_id     BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    made_at        INTEGER NOT NULL,
    next_try_at    INTEGER NOT NULL,
    tries          INTEGER NOT NULL DEFAULT 0,
    -- What the message itself does not say about who it wakes.
    mention_reply  INTEGER NOT NULL CHECK (mention_reply IN (0, 1)),
    mass_authority BLOB,
    mention_only   TEXT,
    -- The only devices still to be woken, or null for everybody's.
    waiting        TEXT
) STRICT, WITHOUT ROWID;
