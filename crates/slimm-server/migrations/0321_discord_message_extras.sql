-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What a bot sent through the Discord-compatible API and slim-m has no place
-- for, such as a green button or a footer's icon, so the bot reads its own
-- message back unchanged. Written before the message itself, so the live event
-- already carries it; that is why the id references nothing.
CREATE TABLE discord_message_extras (
    message_id BLOB PRIMARY KEY,
    body       TEXT NOT NULL,
    created_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;

-- It may quote the message, so it goes with it, like the rest (migration 0216).
CREATE TRIGGER discord_message_extras_scrub
AFTER UPDATE OF deleted_at ON messages
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    DELETE FROM discord_message_extras WHERE message_id = NEW.id;
END;

CREATE TRIGGER discord_message_extras_drop
AFTER DELETE ON messages
BEGIN
    DELETE FROM discord_message_extras WHERE message_id = OLD.id;
END;
