-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The sync with a Discord server that was copied. docs/discord-compat/design.md, "The sync".

-- One at a time. The token is sealed like every other secret and gone the moment the sync
-- ends; one whose bot belongs to the host of this Space never has it.
CREATE TABLE discord_links (
    id          BLOB PRIMARY KEY,
    state       TEXT NOT NULL CHECK (state IN ('waiting', 'ready', 'running', 'paused', 'ended')),
    is_hosted   INTEGER NOT NULL DEFAULT 0 CHECK (is_hosted IN (0, 1)),
    -- It ended here, and whoever hosts this Space has yet to hear of it.
    owes_end    INTEGER NOT NULL DEFAULT 0 CHECK (owes_end IN (0, 1)),
    token       TEXT,
    bot_id      INTEGER NOT NULL,
    bot_name    TEXT NOT NULL,
    only_guild  INTEGER,
    guild_id    INTEGER,
    guild_name  TEXT NOT NULL DEFAULT '',
    owner_id    INTEGER,
    space       TEXT NOT NULL,
    agreed_at   INTEGER,
    -- What a channel does that joins from now on.
    mode        TEXT NOT NULL DEFAULT 'replies' CHECK (mode IN ('replies', 'both', 'in')),
    -- Whether the bot may use webhooks there at all.
    may_write   INTEGER NOT NULL DEFAULT 1 CHECK (may_write IN (0, 1)),
    options     TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(options)),
    problem     TEXT,
    -- The gateway session, up to the last event that was applied.
    session     TEXT,
    session_url TEXT,
    session_seq INTEGER NOT NULL DEFAULT 0,
    -- Something may have been missed before that session: read the channels first.
    is_behind   INTEGER NOT NULL DEFAULT 1 CHECK (is_behind IN (0, 1)),
    -- When it last surely heard Discord. A channel that was made there since is new.
    heard_at    INTEGER,
    last_message_at INTEGER,
    -- When it first ran. What was said on Discord before that is no news to anybody here.
    started_at  INTEGER,
    -- Too many deletes at once, from one side each: they wait for an administrator.
    held_in     INTEGER NOT NULL DEFAULT 0 CHECK (held_in IN (0, 1)),
    held_out    INTEGER NOT NULL DEFAULT 0 CHECK (held_out IN (0, 1)),
    -- Only deletes that were held back still cross, and then it is over.
    is_ending   INTEGER NOT NULL DEFAULT 0 CHECK (is_ending IN (0, 1)),
    -- Messages that were not carried because another bridge had them from here.
    repeats     INTEGER NOT NULL DEFAULT 0,
    -- Whether the whole list of bans was read once. What stood in it then is no news.
    knows_bans  INTEGER NOT NULL DEFAULT 0 CHECK (knows_bans IN (0, 1)),
    started_by  BLOB REFERENCES users(id) ON DELETE SET NULL,
    created_at  INTEGER NOT NULL,
    updated_at  INTEGER NOT NULL,
    ended_at    INTEGER
) STRICT;
CREATE UNIQUE INDEX discord_links_one_at_a_time ON discord_links((1)) WHERE state != 'ended';
CREATE INDEX discord_links_started_by ON discord_links(started_by) WHERE started_by IS NOT NULL;

-- Channels and threads of the sync. Empty while there is none, which is what every trigger
-- looks at first.
CREATE TABLE discord_link_channels (
    channel_id  BLOB PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
    -- Null until a channel or thread that was made here exists there as well.
    snowflake   INTEGER UNIQUE,
    -- The linked channel a thread belongs to.
    parent      BLOB REFERENCES channels(id) ON DELETE CASCADE,
    -- 'replies': everything of Discord comes here, and only answers that somebody sends there go out.
    mode        TEXT NOT NULL DEFAULT 'replies' CHECK (mode IN ('replies', 'both', 'in', 'out', 'off')),
    -- What is numbered above this here is for the sync; the rest is history.
    seq_from    INTEGER NOT NULL,
    -- The same for what came from Discord, which can be answered there. It never moves.
    came_from   INTEGER NOT NULL DEFAULT 0,
    -- The newest message of Discord that was dealt with.
    read_to     INTEGER NOT NULL,
    -- More came from Discord than one channel takes at once: the rest up to here is read from
    -- there step by step. Null when nothing is left to read.
    behind_to   INTEGER,
    -- Why a direction carries nothing at the moment.
    closed_in   TEXT,
    closed_out  TEXT,
    -- Fewer people could read this channel here than there will. Once that is over it starts at
    -- its newest message, and nothing from before is ever sent.
    is_shut     INTEGER NOT NULL DEFAULT 0 CHECK (is_shut IN (0, 1)),
    -- When what is said on Discord may last have begun to come here. What was said or changed
    -- there before that stays there, whoever finds it later.
    open_since  INTEGER NOT NULL DEFAULT 0,
    -- Every change of who may read the channel here is counted in the step that makes it, as the
    -- program that compares the rules with Discord's can be late or away. `unsure_from` is the
    -- last message before the first change nobody compared yet, and `unsure_at` its time.
    rules       INTEGER NOT NULL DEFAULT 0,
    unsure_from INTEGER,
    unsure_at   INTEGER,
    -- The name, topic and place both sides last agreed on.
    base        TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(base)),
    -- The slow second look goes from the newest message down to here.
    swept_to    INTEGER,
    is_swept    INTEGER NOT NULL DEFAULT 0 CHECK (is_swept IN (0, 1)),
    problem     TEXT
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_link_channels_parent ON discord_link_channels(parent) WHERE parent IS NOT NULL;

-- Webhooks of this and earlier syncs. The id stays after the end, so that a later copy or sync
-- knows its own messages.
CREATE TABLE discord_link_webhooks (
    id          INTEGER PRIMARY KEY,
    link_id     BLOB NOT NULL REFERENCES discord_links(id) ON DELETE CASCADE,
    snowflake   INTEGER NOT NULL,
    -- Sealed, and null once the webhook is deleted.
    token       TEXT
) STRICT;
CREATE INDEX discord_link_webhooks_link ON discord_link_webhooks(link_id);

-- Who somebody is on that server now, by Discord's number. The copy's own table loses everybody
-- who links their account, and it is those the sync has to know best. Empty without one.
CREATE TABLE discord_link_people (
    snowflake   INTEGER PRIMARY KEY,
    is_member   INTEGER NOT NULL DEFAULT 1 CHECK (is_member IN (0, 1)),
    -- Their name on that server, not the one of their account.
    name        TEXT NOT NULL DEFAULT '',
    avatar      TEXT,
    roles       TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(roles)),
    is_banned   INTEGER NOT NULL DEFAULT 0 CHECK (is_banned IN (0, 1))
) STRICT;

-- Channels of Discord that appeared while the sync was making one there. Which of them is its
-- own is known only after that. `new_since` tells a new one from one that was hidden from the
-- bot, and `last` is the last message heard in it meanwhile.
CREATE TABLE discord_link_unsettled (
    snowflake   INTEGER PRIMARY KEY,
    new_since   INTEGER NOT NULL,
    last        INTEGER
) STRICT;
