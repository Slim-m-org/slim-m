-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Taking a copied Discord server out again. It goes on after a restart, so where it stands is here.
CREATE TABLE discord_removals (
    id          INTEGER PRIMARY KEY CHECK (id = 1),
    guild_id    INTEGER NOT NULL,
    guild_name  TEXT NOT NULL,
    started_by  BLOB REFERENCES users(id) ON DELETE SET NULL,
    started_at  INTEGER NOT NULL,
    finished_at INTEGER,
    -- What is gone so far, and what stayed because members use it.
    done        TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(done))
) STRICT;

-- Every message that is deleted for good is looked for in these.
CREATE INDEX message_ops_of_message ON message_ops(message_id);
CREATE INDEX saved_messages_message ON saved_messages(message_id);
CREATE INDEX user_favorites_message ON user_favorites(message_id) WHERE message_id IS NOT NULL;
