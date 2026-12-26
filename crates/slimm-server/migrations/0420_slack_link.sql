-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Members can link their Slack account (decision 0164), and are the copied person it proves them to
-- be. Who somebody is at Slack takes a workspace as well, so a copied person keeps theirs.

-- Null for people copied before this, whose workspace is the one server in `guilds`, and for
-- somebody no list names; 0 when the export did not say or two of them disagreed.
ALTER TABLE imported_people ADD COLUMN workspace INTEGER;

DROP VIEW discord_people;

-- The provider checks take 'slack'. `external_id` is `<workspace>:<person>` for it, and `person`
-- the second half once a copy confirmed the first.
CREATE TABLE linked_accounts_v3 (
    user_id           BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    provider          TEXT NOT NULL CHECK (provider IN ('discord', 'steam', 'slack')),
    external_id       TEXT NOT NULL CHECK (length(external_id) BETWEEN 1 AND 64),
    username          TEXT NOT NULL CHECK (length(username) BETWEEN 1 AND 64),
    display_name      TEXT CHECK (display_name IS NULL OR length(display_name) <= 64),
    linked_at         INTEGER NOT NULL,
    avatar_updated_at INTEGER,
    share_activity    INTEGER NOT NULL DEFAULT 0 CHECK (share_activity IN (0, 1)),
    person            TEXT CHECK (person IS NULL OR provider = 'slack'),
    PRIMARY KEY (user_id, provider),
    UNIQUE (provider, external_id)
) STRICT, WITHOUT ROWID;
INSERT INTO linked_accounts_v3
    (user_id, provider, external_id, username, display_name, linked_at, avatar_updated_at, share_activity)
SELECT user_id, provider, external_id, username, display_name, linked_at, avatar_updated_at, share_activity
FROM linked_accounts;
DROP TABLE linked_accounts;
ALTER TABLE linked_accounts_v3 RENAME TO linked_accounts;
CREATE INDEX linked_accounts_person ON linked_accounts(person) WHERE person IS NOT NULL;

CREATE TABLE link_states_v3 (
    state      TEXT PRIMARY KEY CHECK (length(state) BETWEEN 32 AND 128),
    user_id    BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    provider   TEXT NOT NULL CHECK (provider IN ('discord', 'steam', 'slack')),
    expires_at INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
INSERT INTO link_states_v3 SELECT state, user_id, provider, expires_at FROM link_states;
DROP TABLE link_states;
ALTER TABLE link_states_v3 RENAME TO link_states;

CREATE TABLE link_handoffs_v3 (
    handoff_hash TEXT PRIMARY KEY CHECK (length(handoff_hash) BETWEEN 32 AND 128),
    user_id      BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    provider     TEXT NOT NULL CHECK (provider IN ('discord', 'steam', 'slack')),
    external_id  TEXT NOT NULL CHECK (length(external_id) BETWEEN 1 AND 64),
    username     TEXT NOT NULL CHECK (length(username) BETWEEN 1 AND 64),
    display_name TEXT CHECK (display_name IS NULL OR length(display_name) <= 64),
    avatar_hash  TEXT CHECK (avatar_hash IS NULL OR length(avatar_hash) <= 64),
    expires_at   INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
INSERT INTO link_handoffs_v3
SELECT handoff_hash, user_id, provider, external_id, username, display_name, avatar_hash, expires_at
FROM link_handoffs;
DROP TABLE link_handoffs;
ALTER TABLE link_handoffs_v3 RENAME TO link_handoffs;

-- Which member is who among the copied people. A link that counts says more than an
-- administrator's word, for each origin on its own.
CREATE VIEW discord_people AS
    SELECT user_id, external_id FROM linked_accounts WHERE provider = 'discord'
    UNION ALL
    SELECT user_id, person FROM linked_accounts WHERE person IS NOT NULL
    UNION ALL
    SELECT v.user_id, CAST(v.snowflake AS TEXT) FROM discord_vouched v
     WHERE NOT EXISTS (SELECT 1 FROM linked_accounts l WHERE l.user_id = v.user_id AND l.provider = v.origin
                          AND (l.provider = 'discord' OR l.person IS NOT NULL))
       AND NOT EXISTS (SELECT 1 FROM linked_accounts l
                        WHERE l.provider = 'discord' AND l.external_id = CAST(v.snowflake AS TEXT))
       AND NOT EXISTS (SELECT 1 FROM linked_accounts l WHERE l.person = CAST(v.snowflake AS TEXT));
