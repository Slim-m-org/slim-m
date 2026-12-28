-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- End-to-end encrypted calls (decision 0171). Both columns are a wish for the next call: what a
-- running call is stands in `running_calls`.

-- Whether calls in this channel are to be encrypted. 0 is what every existing channel keeps.
ALTER TABLE channels ADD COLUMN call_encrypted INTEGER NOT NULL DEFAULT 0
    CHECK (call_encrypted IN (0, 1));

-- Whether this Space allows encrypted calls at all. 0 makes every new call a normal one, direct
-- and group calls included, and changes no channel's own column.
ALTER TABLE space_settings ADD COLUMN encrypted_calls_allowed INTEGER NOT NULL DEFAULT 1
    CHECK (encrypted_calls_allowed IN (0, 1));
