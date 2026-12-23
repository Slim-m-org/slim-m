-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Rights Discord has and this server has no right of its own for, as somebody with Manage Server
-- approved them for one bot. Only the Discord-compatible API reads them. `rights` holds
-- Discord's own bits.
CREATE TABLE discord_bot_rights (
    user_id BLOB PRIMARY KEY NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    rights INTEGER NOT NULL
) WITHOUT ROWID;
