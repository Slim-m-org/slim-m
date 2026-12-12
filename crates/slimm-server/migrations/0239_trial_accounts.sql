-- SPDX-License-Identifier: AGPL-3.0-only
-- Trial accounts: a username and a cookie, no password, removed after a week without a visit.
-- Off by default for the space and for every invite, so an upgrade changes nothing until an admin opts in.
ALTER TABLE space_settings ADD COLUMN trial_accounts INTEGER NOT NULL DEFAULT 0
    CHECK (trial_accounts IN (0, 1));

ALTER TABLE invites ADD COLUMN allow_trial INTEGER NOT NULL DEFAULT 0
    CHECK (allow_trial IN (0, 1));

-- One row per live trial account; deleting the row is what makes it a normal account.
CREATE TABLE trial_accounts (
    user_id      BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    created_at   INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL
) STRICT;

CREATE INDEX trial_accounts_last_seen ON trial_accounts(last_seen_at);
