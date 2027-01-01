-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What the sync with a Discord server knows of single messages. docs/discord-compat/design.md, "The sync".

-- Which message here is which message there. A long text is several of them.
CREATE TABLE discord_link_messages (
    message_id  BLOB NOT NULL,
    part        INTEGER NOT NULL,
    -- Null while it is on its way, and for a message that was not sent.
    snowflake   INTEGER,
    place       INTEGER NOT NULL,
    webhook     INTEGER NOT NULL,
    state       TEXT NOT NULL CHECK (state IN ('sending', 'sent', 'skipped')),
    at          INTEGER NOT NULL,
    -- A hash of what Discord was last sent, to tell whether anything changed.
    sent        BLOB,
    -- A hash of the name and words, by which it is found there when no answer came.
    mark        BLOB,
    -- The sync itself is taking this one back, because the text got shorter or it landed in the
    -- wrong channel. Hearing that it is gone there deletes nothing here.
    is_leaving  INTEGER NOT NULL DEFAULT 0 CHECK (is_leaving IN (0, 1)),
    PRIMARY KEY (message_id, part)
) STRICT, WITHOUT ROWID;
CREATE UNIQUE INDEX discord_link_messages_snowflake
    ON discord_link_messages(snowflake) WHERE snowflake IS NOT NULL;
CREATE INDEX discord_link_messages_sending ON discord_link_messages(place) WHERE state = 'sending';
-- For the count of messages that stay here.
CREATE INDEX discord_link_messages_skipped ON discord_link_messages(message_id) WHERE state = 'skipped';

-- What the bot shows on Discord for everybody here. 'coming' and 'leaving' are on their
-- way; 'taken' is one that somebody there took off, which is not put back.
CREATE TABLE discord_link_marks (
    message_id  BLOB NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    emoji       TEXT NOT NULL,
    state       TEXT NOT NULL CHECK (state IN ('coming', 'on', 'leaving', 'taken')),
    PRIMARY KEY (message_id, emoji)
) STRICT, WITHOUT ROWID;

-- Reactions of members that they made on Discord, so they are not counted twice.
CREATE TABLE discord_link_reactors (
    message_id  BLOB NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    emoji       TEXT NOT NULL,
    user_id     BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    -- They had reacted here as well, which stays when they take it back there.
    was_here    INTEGER NOT NULL CHECK (was_here IN (0, 1)),
    PRIMARY KEY (message_id, emoji, user_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_link_reactors_user ON discord_link_reactors(user_id);

-- Messages of Discord that have to be looked at once more: deleted ones that wait for the
-- copy to bring them or for an administrator, and changed ones that are read again.
CREATE TABLE discord_link_notes (
    snowflake   INTEGER PRIMARY KEY,
    channel     INTEGER NOT NULL,
    is_gone     INTEGER NOT NULL CHECK (is_gone IN (0, 1)),
    -- An administrator let this delete go, so it does not count again.
    is_free     INTEGER NOT NULL DEFAULT 0 CHECK (is_free IN (0, 1)),
    version     INTEGER NOT NULL DEFAULT 1,
    created_at  INTEGER NOT NULL
) STRICT;

-- Messages that were deleted on Discord with many others, and that an administrator chose to keep
-- here when the sync ended. A later one finds them missing there and has to leave them alone.
CREATE TABLE discord_link_kept (
    snowflake   INTEGER PRIMARY KEY
) STRICT;

-- Messages whose delete crossed lately, from here or from Discord. When there are too many the
-- rest waits for an administrator, and a restart does not begin the count again.
CREATE TABLE discord_link_lately (
    from_here   INTEGER NOT NULL CHECK (from_here IN (0, 1)),
    message_id  BLOB NOT NULL,
    at          INTEGER NOT NULL,
    PRIMARY KEY (from_here, message_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_link_lately_at ON discord_link_lately(from_here, at);

-- What was carried in the last two minutes, as hashes, to notice another bridge that brings it
-- back, also after a restart.
CREATE TABLE discord_link_echoes (
    channel_id  BLOB NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
    mark        BLOB NOT NULL,
    author      BLOB NOT NULL,
    at          INTEGER NOT NULL,
    PRIMARY KEY (channel_id, mark)
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_link_echoes_at ON discord_link_echoes(at);

-- What was said on Discord and must not appear here, nor later when the channels are compared
-- again: messages of somebody timed out or banned here, and of times when the way in was closed.
-- By Discord's numbers, from `first` to `last`, so a channel that is closed for long is one row.
CREATE TABLE discord_link_withheld (
    channel_id  BLOB NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
    first       INTEGER NOT NULL,
    last        INTEGER NOT NULL CHECK (last >= first),
    PRIMARY KEY (channel_id, first)
) STRICT, WITHOUT ROWID;

-- Edits of the same people: the newest one of each message that stays there.
CREATE TABLE discord_link_withheld_edits (
    snowflake   INTEGER PRIMARY KEY,
    edited_at   INTEGER NOT NULL
) STRICT;
