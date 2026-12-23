-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What a copy needs to compare its counts with Discord's for any stretch of time.

-- Messages that count on one side only: +1 for one of Discord's that was left out
-- here on purpose, -1 for one that is here and not on Discord.
CREATE TABLE discord_count_offsets (
    channel  INTEGER NOT NULL,
    reason   TEXT NOT NULL CHECK (reason IN ('pointer', 'left_out', 'unreadable', 'made', 'gone')),
    item     INTEGER NOT NULL,
    at       INTEGER NOT NULL,
    by       INTEGER NOT NULL CHECK (by IN (-1, 1)),
    PRIMARY KEY (channel, reason, item)
) STRICT, WITHOUT ROWID;

-- When a channel was first seen, which is when its newest message was noted down.
ALTER TABLE discord_channels ADD COLUMN seen_at INTEGER NOT NULL DEFAULT 0;

-- Deleted messages still count for what was copied; the index for live ones leaves them out.
CREATE INDEX messages_channel_created_deleted
    ON messages(channel_id, created_at) WHERE deleted_at IS NOT NULL;
