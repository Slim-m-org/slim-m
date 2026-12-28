-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What an account had linked while it waited to be let in and has let go of, so that a ban covers
-- it as well. Gone once the account is in, or after 30 days without a ban.
CREATE TABLE join_dropped_links (
    user_id     BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    provider    TEXT NOT NULL CHECK (provider IN ('discord', 'slack')),
    external_id TEXT NOT NULL,
    person      TEXT,
    dropped_at  INTEGER NOT NULL,
    PRIMARY KEY (user_id, provider, external_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX join_dropped_links_by_discord_number
    ON join_dropped_links (CAST(external_id AS INTEGER)) WHERE provider = 'discord';
CREATE INDEX join_dropped_links_by_person_number
    ON join_dropped_links (CAST(person AS INTEGER)) WHERE person IS NOT NULL;

-- Triggers, because more than one path ends or replaces a link.
CREATE TRIGGER linked_accounts_dropped AFTER DELETE ON linked_accounts
WHEN OLD.provider IN ('discord', 'slack')
 AND EXISTS (SELECT 1 FROM pending_members WHERE user_id = OLD.user_id AND held = 1)
BEGIN
    INSERT OR REPLACE INTO join_dropped_links (user_id, provider, external_id, person, dropped_at)
    VALUES (OLD.user_id, OLD.provider, OLD.external_id, OLD.person,
            CAST(unixepoch('subsec') * 1000 AS INTEGER));
END;
CREATE TRIGGER linked_accounts_replaced AFTER UPDATE OF external_id ON linked_accounts
WHEN OLD.provider IN ('discord', 'slack') AND OLD.external_id != NEW.external_id
 AND EXISTS (SELECT 1 FROM pending_members WHERE user_id = OLD.user_id AND held = 1)
BEGIN
    INSERT OR REPLACE INTO join_dropped_links (user_id, provider, external_id, person, dropped_at)
    VALUES (OLD.user_id, OLD.provider, OLD.external_id, OLD.person,
            CAST(unixepoch('subsec') * 1000 AS INTEGER));
END;

DROP VIEW barred_people;
CREATE VIEW barred_people AS
    SELECT snowflake FROM imported_people WHERE is_banned != 0
    UNION ALL
    SELECT p.snowflake FROM imported_people p JOIN space_removals r ON r.user_id = p.user_id
    UNION ALL
    SELECT m.snowflake FROM discord_members m JOIN space_removals r ON r.user_id = m.user_id
    UNION ALL
    SELECT CAST(l.external_id AS INTEGER) FROM linked_accounts l JOIN space_removals r ON r.user_id = l.user_id
     WHERE l.provider = 'discord'
    UNION ALL
    SELECT CAST(l.person AS INTEGER) FROM linked_accounts l JOIN space_removals r ON r.user_id = l.user_id
     WHERE l.person IS NOT NULL
    UNION ALL
    SELECT CAST(d.external_id AS INTEGER) FROM join_dropped_links d JOIN space_removals r ON r.user_id = d.user_id
     WHERE d.provider = 'discord'
    UNION ALL
    SELECT CAST(d.person AS INTEGER) FROM join_dropped_links d JOIN space_removals r ON r.user_id = d.user_id
     WHERE d.person IS NOT NULL;
