-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What a later copy and a removal have to know to do neither too much nor too little.

-- Two servers can be copied into one Space, and one of them can be taken out again.
ALTER TABLE discord_objects ADD COLUMN guild_id INTEGER NOT NULL DEFAULT 0;
UPDATE discord_objects SET guild_id = COALESCE(
    (SELECT guild_id FROM discord_imports WHERE guild_id IS NOT NULL ORDER BY created_at DESC LIMIT 1), 0);
ALTER TABLE imported_people ADD COLUMN guilds TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(guilds));
UPDATE imported_people SET guilds = json_array(COALESCE(
    (SELECT guild_id FROM discord_imports WHERE guild_id IS NOT NULL ORDER BY created_at DESC LIMIT 1), 0));

-- Who read a channel on Discord when it was made here. Its rules alone do not say: a server
-- can take a right from everybody for all of its channels at once.
ALTER TABLE discord_channels DROP COLUMN rules;
ALTER TABLE discord_channels ADD COLUMN readers TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(readers));
-- A finished channel that a later copy looks at again.
ALTER TABLE discord_channels ADD COLUMN reopened INTEGER NOT NULL DEFAULT 0 CHECK (reopened IN (0, 1));

-- Channels whose copy an administrator has to decide about: Discord has none of it any more,
-- because the channel is deleted or because it shows nothing where much was.
CREATE TABLE discord_gone (
    channel    INTEGER PRIMARY KEY,
    guild_id   INTEGER NOT NULL,
    is_deleted INTEGER NOT NULL CHECK (is_deleted IN (0, 1)),
    messages   INTEGER NOT NULL,
    -- Only what was said before this; later words are not what the question was about.
    up_to      INTEGER NOT NULL,
    state      TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open', 'kept', 'deleting', 'deleted'))
) STRICT;
