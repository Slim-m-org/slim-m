-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- One more reason why a message of Discord's is not here: a message in another channel has its id.
CREATE TABLE discord_count_offsets_new (
    channel  INTEGER NOT NULL,
    reason   TEXT NOT NULL CHECK (reason IN ('pointer', 'left_out', 'unreadable', 'made', 'gone', 'taken')),
    item     INTEGER NOT NULL,
    at       INTEGER NOT NULL,
    by       INTEGER NOT NULL CHECK (by IN (-1, 1)),
    PRIMARY KEY (channel, reason, item)
) STRICT, WITHOUT ROWID;
INSERT INTO discord_count_offsets_new (channel, reason, item, at, by)
    SELECT channel, reason, item, at, by FROM discord_count_offsets;
DROP TABLE discord_count_offsets;
ALTER TABLE discord_count_offsets_new RENAME TO discord_count_offsets;
