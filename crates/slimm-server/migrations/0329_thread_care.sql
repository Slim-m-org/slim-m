-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Threads that only channel managers may write in, and who was asked into a thread or left it.
CREATE TABLE thread_locks (
    channel_id BLOB NOT NULL PRIMARY KEY REFERENCES channels(id)
) STRICT, WITHOUT ROWID;

-- Whoever wrote in a thread is in it without a row; one with `left_at` set is out of it until
-- they write again.
CREATE TABLE thread_members (
    channel_id BLOB    NOT NULL REFERENCES channels(id),
    user_id    BLOB    NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    joined_at  INTEGER NOT NULL,
    left_at    INTEGER,
    PRIMARY KEY (channel_id, user_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX thread_members_user ON thread_members (user_id);

-- What a bot gave a thread is kept under the message it hangs off, because that is stored before
-- the thread is there. It goes with the thread too.
DROP TRIGGER discord_channel_extras_scrub;
CREATE TRIGGER discord_channel_extras_scrub
AFTER UPDATE OF deleted_at ON channels
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    DELETE FROM discord_channel_extras WHERE channel_id IN (NEW.id, NEW.parent_message_id);
END;

DROP TRIGGER discord_channel_extras_drop;
CREATE TRIGGER discord_channel_extras_drop
AFTER DELETE ON channels
BEGIN
    DELETE FROM discord_channel_extras WHERE channel_id IN (OLD.id, OLD.parent_message_id);
END;
