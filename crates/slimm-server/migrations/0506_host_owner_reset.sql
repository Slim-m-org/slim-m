-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The host of a Space can hand its owner a new password. While one of the owner's devices is in
-- use they are asked first, and this is that question: at most one, about the owner it names.
CREATE TABLE host_owner_reset (
    id          INTEGER PRIMARY KEY CHECK (id = 1),
    user_id     BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    asked_at    INTEGER NOT NULL,
    -- From then on it goes on without an answer.
    open_from   INTEGER NOT NULL,
    is_me       INTEGER CHECK (is_me IN (0, 1)),
    answered_at INTEGER
) STRICT;
