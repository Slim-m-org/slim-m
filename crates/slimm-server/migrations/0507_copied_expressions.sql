-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What became of each emoji, sticker and sound of a copied Discord server. The lists themselves
-- are in discord_objects; one without a row here was not asked for yet.
CREATE TABLE copied_expressions (
    kind        TEXT NOT NULL CHECK (kind IN ('emoji', 'sticker', 'sound')),
    -- Discord's number, under which its public file store has the file.
    snowflake   INTEGER NOT NULL,
    guild_id    INTEGER NOT NULL,
    -- 'here' stays when somebody removes it here, so that it does not come back.
    state       TEXT NOT NULL CHECK (state IN ('here', 'later', 'never')),
    -- What it was called here when it came.
    name        TEXT,
    -- Why it is not here, in words for an administrator.
    problem     TEXT,
    tries       INTEGER NOT NULL DEFAULT 0,
    next_try_at INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (kind, snowflake)
) STRICT, WITHOUT ROWID;
CREATE INDEX copied_expressions_of_guild ON copied_expressions(guild_id);

-- Where bringing them raised the administrator's limit on custom emoji, for the report.
CREATE TABLE copied_emoji_limits (
    guild_id INTEGER PRIMARY KEY,
    was      INTEGER NOT NULL,
    raised   INTEGER NOT NULL
) STRICT;

-- A GIF that has one is moving by its type; a WebP or a PNG can be either.
ALTER TABLE custom_emoji ADD COLUMN is_moving INTEGER NOT NULL DEFAULT 0 CHECK (is_moving IN (0, 1));

-- How loud a clip is before each listener's own setting. Discord gives every sound one.
ALTER TABLE soundboard_clips ADD COLUMN volume REAL NOT NULL DEFAULT 1 CHECK (volume BETWEEN 0 AND 1);
-- Copied clips take no place away from those people add here.
ALTER TABLE soundboard_clips ADD COLUMN is_copied INTEGER NOT NULL DEFAULT 0 CHECK (is_copied IN (0, 1));
