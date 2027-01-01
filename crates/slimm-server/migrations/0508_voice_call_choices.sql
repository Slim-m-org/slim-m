-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A person's last word about their call: the channel and the device they chose it on, and
-- the device they have hung up on since, if any. Kept so a restart cannot put anybody back into
-- a call.
CREATE TABLE voice_call_choices (
    user_id    BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    channel_id BLOB NOT NULL,
    device_id  BLOB NOT NULL,
    tab        TEXT,
    hung_up_on BLOB,
    changed_at INTEGER NOT NULL
) STRICT;
