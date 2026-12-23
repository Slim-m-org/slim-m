-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The picture one post through a webhook is shown with, beside the name in
-- webhook_message_usernames and by the same rule: a label of the post, never
-- the account's own picture. It is an address elsewhere, or one of this
-- server's own pictures by name, exactly as an embed keeps its pictures.
CREATE TABLE webhook_message_pictures (
    message_id BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    url        TEXT NOT NULL
) STRICT;

-- Goes with a deleted message, as its name does in 0216.
CREATE TRIGGER webhook_message_pictures_scrub_on_delete
AFTER UPDATE OF deleted_at ON messages
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    DELETE FROM webhook_message_pictures WHERE message_id = NEW.id;
END;
