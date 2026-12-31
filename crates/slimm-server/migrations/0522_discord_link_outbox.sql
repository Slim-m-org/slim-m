-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What is on its way from here to Discord. docs/discord-compat/design.md, "The sync".

-- Which messages here Discord has not heard of yet. A row says that something
-- changed and not what; `version` tells whether it changed again meanwhile.
CREATE TABLE discord_link_outbox (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    message_id  BLOB NOT NULL,
    line        TEXT NOT NULL CHECK (line IN ('words', 'marks', 'pin')),
    channel_id  BLOB NOT NULL,
    version     INTEGER NOT NULL DEFAULT 1,
    tries       INTEGER NOT NULL DEFAULT 0,
    not_before  INTEGER NOT NULL DEFAULT 0,
    -- Why it did not work several times. It is tried again later, and nothing waits behind it.
    why         TEXT,
    -- An administrator let this delete go, so it does not count again.
    is_free     INTEGER NOT NULL DEFAULT 0 CHECK (is_free IN (0, 1)),
    -- The version of a row whose new words were written while nobody knew who read them.
    unsure      INTEGER,
    created_at  INTEGER NOT NULL DEFAULT (CAST(unixepoch('subsec') * 1000 AS INTEGER)),
    UNIQUE (message_id, line)
) STRICT;
CREATE INDEX discord_link_outbox_channel ON discord_link_outbox(channel_id, line, id);

-- Answers that somebody here chose to send to Discord, and what became of each. It outlives the
-- sync, as who reads the message still wants to know.
CREATE TABLE discord_link_replies (
    message_id  BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    state       TEXT NOT NULL CHECK (state IN ('waiting', 'sent', 'refused')),
    -- Whether it calls whom it answers there, as its author chose for the reply.
    pings       INTEGER NOT NULL CHECK (pings IN (0, 1))
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_link_replies_waiting ON discord_link_replies(message_id) WHERE state = 'waiting';

-- An answer is queued by whoever sends it. Every other message goes only where a channel carries
-- all of them, and nothing below runs further than its condition for the rest.
CREATE TRIGGER discord_link_message_new AFTER INSERT ON messages
WHEN EXISTS (SELECT 1 FROM discord_link_channels
              WHERE channel_id = NEW.channel_id AND mode IN ('both', 'out') AND NEW.seq > seq_from)
BEGIN
    INSERT INTO discord_link_outbox (message_id, line, channel_id)
    VALUES (NEW.id, 'words', NEW.channel_id)
    ON CONFLICT DO UPDATE SET version = version + 1;
END;

-- A change nobody made, such as an age rule or the copy itself, has no actor and stays here.
-- What is there already changes there too, whatever the channel carries by now.
CREATE TRIGGER discord_link_message_changed AFTER INSERT ON message_ops
WHEN NEW.actor_id IS NOT NULL
 AND EXISTS (SELECT 1 FROM discord_link_channels
              WHERE channel_id = NEW.channel_id
                AND (mode IN ('both', 'out')
                     OR EXISTS (SELECT 1 FROM discord_link_messages WHERE message_id = NEW.message_id)
                     OR EXISTS (SELECT 1 FROM discord_link_replies WHERE message_id = NEW.message_id)))
BEGIN
    INSERT INTO discord_link_outbox (message_id, line, channel_id)
    VALUES (NEW.message_id, 'words', NEW.channel_id)
    ON CONFLICT DO UPDATE SET version = version + 1, not_before = 0;
END;

CREATE TRIGGER discord_link_reaction_new AFTER INSERT ON reactions
WHEN EXISTS (SELECT 1 FROM discord_link_channels)
BEGIN
    INSERT INTO discord_link_outbox (message_id, line, channel_id)
    SELECT m.id, 'marks', m.channel_id FROM messages m
      JOIN discord_link_channels c ON c.channel_id = m.channel_id AND c.mode IN ('both', 'out')
     WHERE m.id = NEW.message_id AND m.deleted_at IS NULL
    ON CONFLICT DO UPDATE SET version = version + 1, not_before = 0;
END;

CREATE TRIGGER discord_link_reaction_gone AFTER DELETE ON reactions
WHEN EXISTS (SELECT 1 FROM discord_link_channels)
BEGIN
    DELETE FROM discord_link_reactors
     WHERE message_id = OLD.message_id AND emoji = OLD.emoji AND user_id = OLD.user_id;
    INSERT INTO discord_link_outbox (message_id, line, channel_id)
    SELECT m.id, 'marks', m.channel_id FROM messages m
      JOIN discord_link_channels c ON c.channel_id = m.channel_id AND c.mode IN ('both', 'out')
     WHERE m.id = OLD.message_id AND m.deleted_at IS NULL
    ON CONFLICT DO UPDATE SET version = version + 1, not_before = 0;
END;

CREATE TRIGGER discord_link_pin_new AFTER INSERT ON pinned_messages
WHEN EXISTS (SELECT 1 FROM discord_link_channels
              WHERE channel_id = NEW.channel_id AND mode IN ('both', 'out'))
BEGIN
    INSERT INTO discord_link_outbox (message_id, line, channel_id)
    VALUES (NEW.message_id, 'pin', NEW.channel_id)
    ON CONFLICT DO UPDATE SET version = version + 1, not_before = 0;
END;

CREATE TRIGGER discord_link_pin_gone AFTER DELETE ON pinned_messages
WHEN EXISTS (SELECT 1 FROM discord_link_channels
              WHERE channel_id = OLD.channel_id AND mode IN ('both', 'out'))
BEGIN
    INSERT INTO discord_link_outbox (message_id, line, channel_id)
    SELECT m.id, 'pin', m.channel_id FROM messages m
     WHERE m.id = OLD.message_id AND m.deleted_at IS NULL
    ON CONFLICT DO UPDATE SET version = version + 1, not_before = 0;
END;

-- A thread opened on a message of a channel that carries everything goes there as well.
CREATE TRIGGER discord_link_thread_new AFTER INSERT ON channels
WHEN NEW.parent_message_id IS NOT NULL
 AND EXISTS (SELECT 1 FROM discord_link_channels WHERE mode IN ('both', 'out'))
BEGIN
    INSERT INTO discord_link_channels (channel_id, parent, mode, seq_from, read_to)
    SELECT NEW.id, c.channel_id, c.mode, 0, 0 FROM messages m
      JOIN discord_link_channels c ON c.channel_id = m.channel_id AND c.parent IS NULL AND c.mode IN ('both', 'out')
     WHERE m.id = NEW.parent_message_id
    ON CONFLICT DO NOTHING;
END;
