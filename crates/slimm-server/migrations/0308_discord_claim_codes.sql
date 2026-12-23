-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- One-time codes that make a member the person behind a copied account without a link to
-- Discord: an administrator vouches for them.

-- Only the hash is kept. It goes with the copied account: when somebody links that Discord
-- account, when the person is erased and when the copy is taken out.
CREATE TABLE discord_claim_codes (
    code_hash   TEXT PRIMARY KEY,
    imported_id BLOB NOT NULL UNIQUE REFERENCES imported_people(user_id) ON DELETE CASCADE,
    issued_by   BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    expires_at  INTEGER NOT NULL
) STRICT;
CREATE INDEX discord_claim_codes_issuer ON discord_claim_codes(issued_by);

-- Whom a code made somebody from Discord.
CREATE TABLE discord_vouched (
    snowflake  INTEGER PRIMARY KEY,
    user_id    BLOB NOT NULL UNIQUE REFERENCES users(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL
) STRICT;

-- Which member is who on Discord. A link proves it, so it says more than an administrator:
-- neither an account that somebody linked nor a member who linked one goes by a code.
CREATE VIEW discord_people AS
    SELECT user_id, external_id FROM linked_accounts WHERE provider = 'discord'
    UNION ALL
    SELECT v.user_id, CAST(v.snowflake AS TEXT) FROM discord_vouched v
     WHERE NOT EXISTS (SELECT 1 FROM linked_accounts l WHERE l.provider = 'discord' AND l.user_id = v.user_id)
       AND NOT EXISTS (SELECT 1 FROM linked_accounts l
                        WHERE l.provider = 'discord' AND l.external_id = CAST(v.snowflake AS TEXT));
