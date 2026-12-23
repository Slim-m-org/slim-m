-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A bot's message as a layout, one JSON document per message like
-- message_components, checked by crate::components::layout before it is written.
-- The message's own text, embeds and buttons still hold what it says, for
-- search and for clients that know no layouts.
CREATE TABLE message_layouts (
    message_id BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    layout TEXT NOT NULL
) STRICT, WITHOUT ROWID;

-- The command a bot's message answers. The name and kind are copied, since the
-- press itself is swept within the hour.
CREATE TABLE message_command_causes (
    message_id BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    user_id BLOB NOT NULL REFERENCES users(id),
    name TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('chat', 'user', 'message'))
) STRICT, WITHOUT ROWID;

-- For the removal of an account.
CREATE INDEX message_command_causes_user ON message_command_causes (user_id);

-- Beside 0216's trigger: a deleted message keeps nothing it said.
CREATE TRIGGER message_layouts_scrub_on_delete
AFTER UPDATE OF deleted_at ON messages
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    DELETE FROM message_layouts WHERE message_id = NEW.id;
    DELETE FROM message_command_causes WHERE message_id = NEW.id;
END;
