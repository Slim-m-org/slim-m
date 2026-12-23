-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- How far the second reading of a channel is, so that a copy that is interrupted goes on there.
CREATE TABLE discord_second_looks (
    channel    INTEGER PRIMARY KEY REFERENCES discord_channels(snowflake) ON DELETE CASCADE,
    -- Read down to this message; nothing when the oldest was reached.
    before     INTEGER,
    -- Between these two numbers here nothing of Discord's was found so far.
    above      INTEGER NOT NULL,
    roof       INTEGER NOT NULL,
    -- Whether Discord showed anything of it.
    is_shown   INTEGER NOT NULL CHECK (is_shown IN (0, 1)),
    -- What was put right on the way, for the report.
    repairs    TEXT NOT NULL CHECK (json_valid(repairs)),
    -- What is gone on Discord is dealt with as well, and the report says so.
    is_settled INTEGER NOT NULL DEFAULT 0 CHECK (is_settled IN (0, 1))
) STRICT;

-- Messages Discord did not show any more. They go together at the end, when their sum is known.
CREATE TABLE discord_second_look_gone (
    channel INTEGER NOT NULL REFERENCES discord_second_looks(channel) ON DELETE CASCADE,
    message BLOB NOT NULL,
    PRIMARY KEY (channel, message)
) STRICT, WITHOUT ROWID;
