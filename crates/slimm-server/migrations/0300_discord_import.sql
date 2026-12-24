-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Copying a Discord server in. docs/discord-compat/mapping.md says what goes where.

-- One copy at a time, and what it needs to go on after a restart. The token is
-- sealed like every other secret and gone the moment the copy ends.
CREATE TABLE discord_imports (
    id           BLOB PRIMARY KEY,
    state        TEXT NOT NULL CHECK (state IN
                     ('waiting', 'ready', 'running', 'paused', 'done', 'cancelled', 'failed')),
    phase        TEXT NOT NULL DEFAULT 'agreement' CHECK (phase IN
                     ('agreement', 'structure', 'people', 'history', 'finishing')),
    token        TEXT,
    bot_name     TEXT NOT NULL DEFAULT '',
    only_guild   INTEGER,
    -- The owner's agreement: which server, who owned it then, for which address.
    guild_id     INTEGER,
    guild_name   TEXT NOT NULL DEFAULT '',
    owner_id     INTEGER,
    space        TEXT NOT NULL DEFAULT '',
    agreed_at    INTEGER,
    options      TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(options)),
    problem      TEXT,
    report       TEXT CHECK (report IS NULL OR json_valid(report)),
    started_by   BLOB REFERENCES users(id) ON DELETE SET NULL,
    created_at   INTEGER NOT NULL,
    updated_at   INTEGER NOT NULL,
    finished_at  INTEGER,
    -- How long it has been reading, without the pauses; the time left comes from it.
    active_ms    INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE UNIQUE INDEX discord_imports_one_at_a_time ON discord_imports((1))
    WHERE state IN ('waiting', 'ready', 'running', 'paused');
CREATE INDEX discord_imports_started_by ON discord_imports(started_by) WHERE started_by IS NOT NULL;

-- Where the walk through each channel and thread stands. Kept after the copy,
-- so another one goes on from here instead of starting over.
CREATE TABLE discord_channels (
    snowflake    INTEGER PRIMARY KEY,
    guild_id     INTEGER NOT NULL,
    channel_id   BLOB REFERENCES channels(id) ON DELETE SET NULL,
    parent       INTEGER,
    kind         INTEGER NOT NULL,
    name         TEXT NOT NULL,
    state        TEXT NOT NULL DEFAULT 'waiting' CHECK (state IN
                     ('waiting', 'reading', 'checking', 'done', 'no_access', 'gone', 'skipped')),
    -- What Discord says it holds, for the order of the walk and the time left.
    expected     INTEGER NOT NULL DEFAULT 0,
    -- Newest message when the walk began: later ones come from the link or the last pass.
    top          INTEGER,
    -- The next page asks for what is older than this.
    before       INTEGER,
    -- The number the next older message takes, and the one below the oldest live message.
    next_seq     INTEGER NOT NULL DEFAULT 0,
    copied       INTEGER NOT NULL DEFAULT 0,
    raw          TEXT NOT NULL CHECK (json_valid(raw))
) STRICT;
CREATE INDEX discord_channels_channel ON discord_channels(channel_id) WHERE channel_id IS NOT NULL;
CREATE INDEX discord_channels_parent ON discord_channels(parent) WHERE parent IS NOT NULL;

-- Everything about the server that has no place of its own, as Discord sent it.
CREATE TABLE discord_objects (
    kind      TEXT NOT NULL,
    snowflake INTEGER NOT NULL,
    raw       TEXT NOT NULL CHECK (json_valid(raw)),
    PRIMARY KEY (kind, snowflake)
) STRICT, WITHOUT ROWID;

-- Who wrote there. The account behind it cannot sign in and is `is_webhook`
-- underneath, which already keeps it out of lists, mentions, counts and push.
CREATE TABLE imported_people (
    user_id       BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    snowflake     INTEGER NOT NULL UNIQUE,
    -- What they are called there; the account may show less, see `imported_people_shown`.
    display_name  TEXT NOT NULL,
    nickname      TEXT,
    is_bot        INTEGER NOT NULL DEFAULT 0 CHECK (is_bot IN (0, 1)),
    is_webhook    INTEGER NOT NULL DEFAULT 0 CHECK (is_webhook IN (0, 1)),
    -- Null once they left; their words stay.
    joined_at     INTEGER,
    roles         TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(roles)),
    banned_reason TEXT,
    is_banned     INTEGER NOT NULL DEFAULT 0 CHECK (is_banned IN (0, 1)),
    avatar        TEXT,
    -- The avatar whose picture is stored here.
    avatar_stored TEXT,
    keep          TEXT CHECK (keep IS NULL OR json_valid(keep))
) STRICT;

-- People who asked to be removed. Only a keyed hash of their Discord id stays,
-- enough to recognise them and not enough to say who they are.
CREATE TABLE imported_people_blocked (
    tag        BLOB PRIMARY KEY CHECK (length(tag) = 32),
    created_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;

-- What a message held that slim-m has no column for, and its text as written on Discord.
CREATE TABLE imported_message_extras (
    message_id BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    body       TEXT NOT NULL CHECK (json_valid(body))
) STRICT, WITHOUT ROWID;

-- Discord gives a number per emoji and not who reacted; members' own reactions add to it.
CREATE TABLE imported_reactions (
    message_id BLOB NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    emoji      TEXT NOT NULL,
    count      INTEGER NOT NULL CHECK (count > 0),
    PRIMARY KEY (message_id, emoji)
) STRICT, WITHOUT ROWID;

CREATE TABLE imported_poll_votes (
    message_id BLOB NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    position   INTEGER NOT NULL,
    count      INTEGER NOT NULL CHECK (count > 0),
    PRIMARY KEY (message_id, position)
) STRICT, WITHOUT ROWID;

-- Replies whose original is older and so not copied yet; empty again at the end.
CREATE TABLE discord_import_replies (
    parent INTEGER NOT NULL,
    child  BLOB NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    PRIMARY KEY (parent, child)
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_import_replies_child ON discord_import_replies(child);

-- Files still to fetch, and those that could not be.
CREATE TABLE discord_import_files (
    id          INTEGER PRIMARY KEY,
    message_id  BLOB NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    channel     INTEGER NOT NULL,
    position    INTEGER NOT NULL,
    snowflake   INTEGER NOT NULL,
    -- An address, which runs out after a day, or a path in Discord's file store.
    address     TEXT NOT NULL,
    filename    TEXT NOT NULL,
    size        INTEGER NOT NULL,
    spoiler     INTEGER NOT NULL DEFAULT 0 CHECK (spoiler IN (0, 1)),
    duration_ms INTEGER,
    waveform    BLOB,
    tries       INTEGER NOT NULL DEFAULT 0,
    problem     TEXT,
    UNIQUE (message_id, position)
) STRICT;
CREATE INDEX discord_import_files_open ON discord_import_files(id) WHERE problem IS NULL;

-- Every difference between the two servers that the report has to name.
CREATE TABLE discord_import_notes (
    import_id BLOB NOT NULL REFERENCES discord_imports(id) ON DELETE CASCADE,
    kind      TEXT NOT NULL,
    subject   TEXT NOT NULL,
    detail    TEXT NOT NULL DEFAULT '',
    count     INTEGER NOT NULL DEFAULT 1,
    PRIMARY KEY (import_id, kind, subject)
) STRICT, WITHOUT ROWID;

-- A deleted message takes all of it along, like its other parts (migration 0216).
CREATE TRIGGER imported_message_parts_scrub
AFTER UPDATE OF deleted_at ON messages
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    DELETE FROM imported_message_extras WHERE message_id = NEW.id;
    DELETE FROM imported_reactions WHERE message_id = NEW.id;
    DELETE FROM imported_poll_votes WHERE message_id = NEW.id;
    DELETE FROM discord_import_replies WHERE child = NEW.id;
    DELETE FROM discord_import_files WHERE message_id = NEW.id;
END;
