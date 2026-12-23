-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Messages Discord showed after the walk, written with them. The copy looks at its end whether each is
-- here and forgets them then; a server that is restarted in between still knows them.
CREATE TABLE discord_caught_up (
    channel INTEGER NOT NULL REFERENCES discord_channels(snowflake) ON DELETE CASCADE,
    message INTEGER NOT NULL,
    PRIMARY KEY (channel, message)
) STRICT, WITHOUT ROWID;
