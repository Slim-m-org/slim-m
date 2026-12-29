-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- For its first hours a new account cannot post links or files, or open private
-- conversations with people it has never talked with.

-- NULL follows the join policy: one day where anybody may join, off otherwise.
ALTER TABLE space_settings ADD COLUMN new_account_limit_seconds INTEGER
    CHECK (new_account_limit_seconds IS NULL
           OR new_account_limit_seconds IN (0, 3600, 86400, 259200, 604800));

-- A role a person handed out counts as trust; one from an invite or an import does not.
ALTER TABLE member_roles ADD COLUMN given_by_hand INTEGER NOT NULL DEFAULT 0;

-- When the last waiting step ended, for an account that had one; the first hours start there.
ALTER TABLE users ADD COLUMN let_in_at INTEGER;

CREATE TABLE new_account_freed (
    user_id  BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    freed_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;

-- Everybody who already had an account is never limited.
INSERT INTO new_account_freed (user_id, freed_at)
SELECT id, CAST(unixepoch('subsec') * 1000 AS INTEGER) FROM users;
