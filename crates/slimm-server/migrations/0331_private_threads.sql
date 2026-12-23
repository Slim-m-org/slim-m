-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A private thread is a channel that only its members see, of those who see the channel it is
-- under. It has no overwrites: what its members may do there is what they may do in that channel.
ALTER TABLE channels ADD COLUMN private_under BLOB REFERENCES channels(id);

CREATE INDEX channels_private_under ON channels (private_under) WHERE private_under IS NOT NULL;

-- Who started it, and whether everybody in it may bring in others.
CREATE TABLE private_threads (
    channel_id BLOB PRIMARY KEY REFERENCES channels(id),
    made_by BLOB REFERENCES users(id),
    invitable INTEGER NOT NULL DEFAULT 1 CHECK (invitable IN (0, 1))
) WITHOUT ROWID;

CREATE INDEX private_threads_made_by ON private_threads (made_by) WHERE made_by IS NOT NULL;

-- It goes with that channel, whichever way the channel goes.
CREATE TRIGGER channels_private_threads_follow
AFTER UPDATE OF deleted_at ON channels
WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL
BEGIN
    UPDATE channels SET deleted_at = NEW.deleted_at
    WHERE private_under = NEW.id AND deleted_at IS NULL;
END;
