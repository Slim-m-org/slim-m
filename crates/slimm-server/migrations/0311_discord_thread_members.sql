-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Who was in a private thread on Discord at the last copy, and the account each has here. Whoever
-- is taken out there since goes out here as well; whom somebody here let in is not in this list.
CREATE TABLE discord_thread_members (
    thread  INTEGER NOT NULL REFERENCES discord_channels(snowflake) ON DELETE CASCADE,
    person  INTEGER NOT NULL,
    user_id BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    PRIMARY KEY (thread, person)
) STRICT, WITHOUT ROWID;
CREATE INDEX discord_thread_members_user ON discord_thread_members(user_id);
