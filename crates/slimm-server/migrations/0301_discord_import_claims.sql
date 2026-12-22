-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Members who are somebody from the copied Discord server.

-- The imported account that stood for a member before they linked their Discord
-- account. It stays as an alias: a client that has old messages stored still
-- finds a name behind them, and whatever a running copy adds to it moves over.
CREATE TABLE imported_people_claims (
    imported_id BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    user_id     BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at  INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
CREATE INDEX imported_people_claims_user ON imported_people_claims(user_id);

-- Discord shows reactions in the order they were first used.
ALTER TABLE imported_reactions ADD COLUMN position INTEGER NOT NULL DEFAULT 0;
