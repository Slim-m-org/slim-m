-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Slash and context menu commands registered through the Discord-compatible
-- API. `body` is the command as sent; the columns beside it are what lookups
-- need. A global and a server command may share a name, the server one wins.
CREATE TABLE discord_commands (
    id         BLOB PRIMARY KEY,
    bot_id     BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    in_guild   INTEGER NOT NULL CHECK (in_guild IN (0, 1)),
    kind       INTEGER NOT NULL CHECK (kind IN (1, 2, 3)),
    name       TEXT NOT NULL,
    body       TEXT NOT NULL,
    version    BLOB NOT NULL,
    created_at INTEGER NOT NULL,
    UNIQUE (bot_id, in_guild, kind, name)
) STRICT, WITHOUT ROWID;

CREATE INDEX discord_commands_name ON discord_commands(kind, name);
