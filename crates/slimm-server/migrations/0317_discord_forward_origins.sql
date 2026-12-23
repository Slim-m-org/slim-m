-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What a copied forward came from, by Discord's word. message_forwards names that message only once
-- it was copied from that channel, because its id may be in use by another one here.
CREATE TABLE discord_forward_origins (
    message_id BLOB PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
    -- The id the original gets when it is copied, and Discord's numbers of it and its channel.
    origin     BLOB NOT NULL,
    snowflake  INTEGER NOT NULL,
    channel    INTEGER NOT NULL,
    written_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_forward_origins_origin ON discord_forward_origins(origin);

CREATE TRIGGER discord_forward_origins_scrub
AFTER UPDATE OF deleted_at ON messages
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    DELETE FROM discord_forward_origins WHERE message_id = NEW.id;
END;
