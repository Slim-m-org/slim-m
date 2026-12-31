-- Emoji of other Discord servers in copied messages. Text and reactions name them by `name`,
-- which the server makes (see store/bot_emoji.rs), so nobody types one and none counts as the
-- Space's own.
CREATE TABLE copied_emoji (
    -- Discord's number, under which its public file store has the picture.
    snowflake   INTEGER PRIMARY KEY,
    id          BLOB NOT NULL UNIQUE CHECK (length(id) = 16),
    name        TEXT NOT NULL UNIQUE,
    sent_name   TEXT NOT NULL,
    animated    INTEGER NOT NULL DEFAULT 0 CHECK (animated IN (0, 1)),
    -- Null until it was fetched, and for good where Discord has none.
    sha256      BLOB REFERENCES attachments(sha256),
    is_gone     INTEGER NOT NULL DEFAULT 0 CHECK (is_gone IN (0, 1)),
    tries       INTEGER NOT NULL DEFAULT 0,
    next_try_at INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE INDEX copied_emoji_picture ON copied_emoji(sha256);
CREATE INDEX copied_emoji_wanted ON copied_emoji(next_try_at) WHERE sha256 IS NULL AND is_gone = 0;

CREATE TABLE copied_emoji_uses (
    snowflake  INTEGER NOT NULL REFERENCES copied_emoji(snowflake) ON DELETE CASCADE,
    message_id BLOB NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    -- Its reaction was brought here, so one that is missing was taken away by a moderator.
    has_reacted INTEGER NOT NULL DEFAULT 0 CHECK (has_reacted IN (0, 1)),
    PRIMARY KEY (snowflake, message_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX copied_emoji_uses_message ON copied_emoji_uses(message_id);

-- In how many messages of a channel each stands, those of its threads too; counted now and then.
-- Whoever may not see the channel is not told of the emoji.
CREATE TABLE copied_emoji_places (
    channel_id BLOB NOT NULL,
    snowflake  INTEGER NOT NULL REFERENCES copied_emoji(snowflake) ON DELETE CASCADE,
    uses       INTEGER NOT NULL,
    PRIMARY KEY (channel_id, snowflake)
) STRICT, WITHOUT ROWID;
CREATE INDEX copied_emoji_places_emoji ON copied_emoji_places(snowflake);

-- Copied messages whose emoji and stickers are still to be looked at.
CREATE TABLE copied_emoji_work (
    message_id BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    -- Until one of its emoji was asked for.
    waits      INTEGER NOT NULL DEFAULT 0 CHECK (waits IN (0, 1))
) STRICT, WITHOUT ROWID;
CREATE INDEX copied_emoji_work_open ON copied_emoji_work(message_id) WHERE waits = 0;

-- How far the messages from before this version have been looked through.
CREATE TABLE copied_emoji_walk (
    id      INTEGER PRIMARY KEY CHECK (id = 1),
    after   BLOB NOT NULL,
    is_done INTEGER NOT NULL DEFAULT 0 CHECK (is_done IN (0, 1))
) STRICT;
INSERT INTO copied_emoji_walk (id, after) VALUES (1, zeroblob(16));

CREATE TRIGGER copied_emoji_new_extras
AFTER INSERT ON imported_message_extras
WHEN instr(NEW.body, '<:') OR instr(NEW.body, '<a:') OR instr(NEW.body, '"reactions"')
     OR instr(NEW.body, '"sticker_items"')
BEGIN
    INSERT INTO copied_emoji_work (message_id) VALUES (NEW.message_id)
        ON CONFLICT DO UPDATE SET waits = 0;
END;

CREATE TRIGGER copied_emoji_other_extras
AFTER UPDATE OF body ON imported_message_extras
WHEN NEW.body != OLD.body
     AND (instr(NEW.body, '<:') OR instr(NEW.body, '<a:') OR instr(NEW.body, '"reactions"')
          OR instr(NEW.body, '"sticker_items"'))
BEGIN
    INSERT INTO copied_emoji_work (message_id) VALUES (NEW.message_id)
        ON CONFLICT DO UPDATE SET waits = 0;
END;

-- A deleted message loses its extras (migration 0300), and with them its share of these.
CREATE TRIGGER copied_emoji_no_extras
AFTER DELETE ON imported_message_extras
BEGIN
    DELETE FROM copied_emoji_uses WHERE message_id = OLD.message_id;
    DELETE FROM copied_emoji_work WHERE message_id = OLD.message_id;
END;
