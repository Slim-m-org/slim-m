-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What a second copy has to know about the first one, and what a copy may not decide alone.

-- Up to where a copied channel counts as read by somebody who never opened it. A row per
-- member and thread would be millions for a large server.
CREATE TABLE copied_history (
    channel_id BLOB PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
    read_to    INTEGER NOT NULL
) STRICT, WITHOUT ROWID;

-- The rules a channel had on Discord when it was made here. Where Discord's are stricter
-- now, nothing new is added until the ones here are as well.
ALTER TABLE discord_channels ADD COLUMN rules TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(rules));
-- When a channel that a new copy brought back had been deleted here. Its messages went
-- with it from that moment on, and come back with it.
ALTER TABLE discord_channels ADD COLUMN revived_at INTEGER;

-- Members who got the roles they had on Discord, which happens once, and the roles
-- among them that only an administrator gives.
CREATE TABLE discord_members (
    snowflake INTEGER PRIMARY KEY,
    user_id   BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    held_back TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(held_back))
) STRICT;
CREATE INDEX discord_members_user ON discord_members(user_id);

CREATE INDEX discord_import_files_failed ON discord_import_files(id) WHERE problem IS NOT NULL;
-- What a later copy adds moves the marks of everybody who had read that channel to its end.
CREATE INDEX read_states_channel ON read_states(channel_id);
