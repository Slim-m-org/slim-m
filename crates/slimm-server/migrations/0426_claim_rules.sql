-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- One rule for who may take over a copied account, for every way there is to do it.

CREATE INDEX linked_accounts_by_discord_number
    ON linked_accounts (CAST(external_id AS INTEGER)) WHERE provider = 'discord';
CREATE INDEX linked_accounts_by_person_number
    ON linked_accounts (CAST(person AS INTEGER)) WHERE person IS NOT NULL;

-- Nobody new becomes them: banned at the source, or their account, or who was or linked them, is out here.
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
     WHERE l.person IS NOT NULL;

-- They claim nothing: a trial account goes after a week, and everything of theirs with it.
CREATE VIEW barred_members AS
    SELECT user_id FROM trial_accounts
    UNION ALL
    SELECT user_id FROM space_removals;

-- A link says who somebody is when they are that person already, or may become them.
CREATE VIEW counted_links AS
    SELECT l.user_id, l.external_id
      FROM (SELECT user_id, external_id FROM linked_accounts WHERE provider = 'discord'
            UNION ALL
            SELECT user_id, person FROM linked_accounts WHERE person IS NOT NULL) l
     WHERE EXISTS (SELECT 1 FROM discord_members m
                    WHERE m.snowflake = CAST(l.external_id AS INTEGER) AND m.user_id = l.user_id)
        OR (NOT EXISTS (SELECT 1 FROM barred_members b WHERE b.user_id = l.user_id)
            AND NOT EXISTS (SELECT 1 FROM barred_people p WHERE p.snowflake = CAST(l.external_id AS INTEGER)));

DROP VIEW discord_people;
CREATE VIEW discord_people AS
    SELECT user_id, external_id FROM counted_links
    UNION ALL
    SELECT v.user_id, CAST(v.snowflake AS TEXT) FROM discord_vouched v
     WHERE NOT EXISTS (SELECT 1 FROM linked_accounts l WHERE l.user_id = v.user_id AND l.provider = v.origin
                          AND (l.provider = 'discord' OR l.person IS NOT NULL))
       AND NOT EXISTS (SELECT 1 FROM counted_links c WHERE c.external_id = CAST(v.snowflake AS TEXT));

-- A trial that holds copied history stays, or removing it would leave those messages with no author.
CREATE VIEW sweepable_trials AS
    SELECT t.user_id, t.last_seen_at FROM trial_accounts t
     WHERE NOT EXISTS (SELECT 1 FROM discord_members m WHERE m.user_id = t.user_id)
       AND NOT EXISTS (SELECT 1 FROM imported_people_claims c WHERE c.user_id = t.user_id)
       AND NOT EXISTS (SELECT 1 FROM messages g WHERE g.author_id = t.user_id AND g.created_at < t.created_at);
