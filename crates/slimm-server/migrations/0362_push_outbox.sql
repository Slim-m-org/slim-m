-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Messages whose push the relay has not answered yet, so that a killed server sends it after its next start.
-- Written only while push is switched on. It holds no text: the push is made again from the message.
-- A list of people or devices is their 16 byte ids one after the other.
CREATE TABLE push_outbox (
    message_id             BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    made_at                INTEGER NOT NULL,
    -- Counted before each try, the first one with the row itself, so a try that ends the server is counted too.
    tries                  INTEGER NOT NULL DEFAULT 1,
    next_try_at            INTEGER NOT NULL,
    -- What the message itself does not say about who it wakes.
    mention_reply          INTEGER NOT NULL CHECK (mention_reply IN (0, 1)),
    mass_authority_user_id BLOB,
    mention_only           BLOB,
    -- Who was connected when it was written, only for one that says @here.
    here                   BLOB,
    -- The only devices still to be woken, or null for everybody's.
    waiting                BLOB
) STRICT, WITHOUT ROWID;
