-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What a new account does before it is in (decision 0172). A row in pending_members exists as
-- long as one step is open; whoever waited before this waits for the rules.

ALTER TABLE pending_members ADD COLUMN rules_due INTEGER NOT NULL DEFAULT 1 CHECK (rules_due IN (0, 1));
ALTER TABLE pending_members ADD COLUMN approval_due INTEGER NOT NULL DEFAULT 0 CHECK (approval_due IN (0, 1));
-- The same approval, asked for because the account may be somebody's who was banned.
ALTER TABLE pending_members ADD COLUMN returning_due INTEGER NOT NULL DEFAULT 0 CHECK (returning_due IN (0, 1));
ALTER TABLE pending_members ADD COLUMN link_due INTEGER NOT NULL DEFAULT 0 CHECK (link_due IN (0, 1));
-- The link was made while another step was still open, and is looked at again before the last one ends.
ALTER TABLE pending_members ADD COLUMN link_passed INTEGER NOT NULL DEFAULT 0 CHECK (link_passed IN (0, 1));
ALTER TABLE pending_members ADD COLUMN email_due INTEGER NOT NULL DEFAULT 0 CHECK (email_due IN (0, 1));
-- Whoever waits for more than the rules, which keeps the account out of the Space altogether.
CREATE VIEW held_members AS
    SELECT user_id, since, rules_due, approval_due, returning_due, link_due, link_passed, email_due
      FROM pending_members
     WHERE approval_due OR returning_due OR link_due OR email_due;

ALTER TABLE space_settings ADD COLUMN join_approval INTEGER NOT NULL DEFAULT 0 CHECK (join_approval IN (0, 1));
ALTER TABLE space_settings ADD COLUMN join_invite_counts INTEGER NOT NULL DEFAULT 0 CHECK (join_invite_counts IN (0, 1));
ALTER TABLE space_settings ADD COLUMN join_returning TEXT NOT NULL DEFAULT 'off' CHECK (join_returning IN ('auto', 'on', 'off'));
ALTER TABLE space_settings ADD COLUMN join_known_account INTEGER NOT NULL DEFAULT 0 CHECK (join_known_account IN (0, 1));
ALTER TABLE space_settings ADD COLUMN join_email INTEGER NOT NULL DEFAULT 0 CHECK (join_email IN (0, 1));
-- When somebody first saved the settings above, with an app that shows who waits. Until then
-- nobody is deleted for waiting too long.
ALTER TABLE space_settings ADD COLUMN join_checks_since INTEGER;

-- Where an account came from, as keyed hashes of a network address or an install's random id.
-- Gone after 30 days without use, or 30 days after a ban.
CREATE TABLE join_marks (
    user_id   BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    tag       BLOB NOT NULL CHECK (length(tag) = 32),
    -- The device an install's mark belongs to; null for an address.
    device_id BLOB,
    seen_at   INTEGER NOT NULL,
    banned_at INTEGER,
    PRIMARY KEY (user_id, tag)
) STRICT, WITHOUT ROWID;
CREATE INDEX join_marks_tag ON join_marks(tag);

-- The proven mail address of an account, as a keyed hash: one address makes one account.
CREATE TABLE join_addresses (
    user_id   BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    tag       BLOB NOT NULL UNIQUE CHECK (length(tag) = 32),
    proven_at INTEGER NOT NULL
) STRICT;

-- The one code that counts for an account. Both hashes are keyed.
CREATE TABLE join_codes (
    user_id    BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    tag        BLOB NOT NULL CHECK (length(tag) = 32),
    code_tag   BLOB NOT NULL CHECK (length(code_tag) = 32),
    tries_left INTEGER NOT NULL,
    expires_at INTEGER NOT NULL
) STRICT;

-- Whose link to a copied person ended the step `link`, so that one of them lets in one account.
CREATE TABLE join_people (
    snowflake INTEGER PRIMARY KEY,
    user_id   BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE
) STRICT;
CREATE INDEX join_people_user ON join_people(user_id);

-- Codes asked for in the last day, which the limits count. The address outlives the account in
-- here, or deleting one would start its count anew.
CREATE TABLE join_mails (
    id      INTEGER PRIMARY KEY,
    user_id BLOB REFERENCES users(id) ON DELETE SET NULL,
    tag     BLOB NOT NULL CHECK (length(tag) = 32),
    -- Where it was asked for, as a keyed hash; null when the address says nothing.
    network BLOB CHECK (network IS NULL OR length(network) = 32),
    -- 0 when the limit of the address was reached and no mail went out.
    is_sent INTEGER NOT NULL CHECK (is_sent IN (0, 1)),
    sent_at INTEGER NOT NULL
) STRICT;
CREATE INDEX join_mails_sent ON join_mails(sent_at);
CREATE INDEX join_mails_user ON join_mails(user_id);
