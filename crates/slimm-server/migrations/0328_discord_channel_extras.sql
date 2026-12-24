-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What a bot gave a channel and slim-m has no place for: its topic as sent, the age mark and
-- whether bots take it for a forum. Written before the channel, so it refers to none.
CREATE TABLE discord_channel_extras (
    channel_id BLOB NOT NULL PRIMARY KEY,
    body       TEXT NOT NULL,
    created_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;

-- It may quote the topic, so it goes with the channel.
CREATE TRIGGER discord_channel_extras_scrub
AFTER UPDATE OF deleted_at ON channels
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    DELETE FROM discord_channel_extras WHERE channel_id = NEW.id;
END;

CREATE TRIGGER discord_channel_extras_drop
AFTER DELETE ON channels
BEGIN
    DELETE FROM discord_channel_extras WHERE channel_id = OLD.id;
END;
