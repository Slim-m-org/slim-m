-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A command run is an interaction of its own kind. The table is rebuilt to widen
-- its CHECK, as migration 0141 did; its rows live a quarter of an hour.
CREATE TABLE interactions_new (
    id BLOB PRIMARY KEY,
    bot_id BLOB NOT NULL,
    clicker_id BLOB NOT NULL,
    channel_id BLOB NOT NULL,
    message_id BLOB,
    custom_id TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    answered_at INTEGER,
    kind TEXT NOT NULL DEFAULT 'button'
        CHECK (kind IN ('button', 'message_menu', 'call_control', 'select', 'form_submit',
                        'command')),
    option_id TEXT,
    form TEXT,
    submitted_id BLOB,
    submitted_fields TEXT
) STRICT, WITHOUT ROWID;

INSERT INTO interactions_new
    (id, bot_id, clicker_id, channel_id, message_id, custom_id, created_at, answered_at, kind,
     option_id, form, submitted_id, submitted_fields)
SELECT id, bot_id, clicker_id, channel_id, message_id, custom_id, created_at, answered_at, kind,
       option_id, form, submitted_id, submitted_fields
FROM interactions;

DROP TABLE interactions;
ALTER TABLE interactions_new RENAME TO interactions;
CREATE INDEX interactions_created_at ON interactions(created_at);

-- How far a bot has answered through the Discord-compatible API: what it said
-- first, and which message "@original" names. Gone with the interaction.
CREATE TABLE discord_interactions (
    interaction_id BLOB PRIMARY KEY,
    reply          INTEGER NOT NULL,
    ephemeral      INTEGER NOT NULL DEFAULT 0 CHECK (ephemeral IN (0, 1)),
    original_id    BLOB,
    -- The id a deferred answer was promised under, until its message exists.
    promised_id    BLOB,
    followups      INTEGER NOT NULL DEFAULT 0,
    -- The form a bot opened, as it spelled it, to answer in the same layout.
    modal          TEXT
) STRICT, WITHOUT ROWID;

CREATE TRIGGER discord_interactions_drop
AFTER DELETE ON interactions
BEGIN
    DELETE FROM discord_interactions WHERE interaction_id = OLD.id;
END;
