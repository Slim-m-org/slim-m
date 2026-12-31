-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- `discord_members` names one account for each copied person, so it cannot say that the bans of
-- two deleted accounts cover the same one. Each ban's own reach is kept here.

CREATE TABLE ban_covered_people (
    snowflake INTEGER NOT NULL,
    user_id   BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    PRIMARY KEY (snowflake, user_id)
) STRICT;
CREATE INDEX ban_covered_people_user ON ban_covered_people(user_id);

INSERT INTO ban_covered_people (snowflake, user_id)
    SELECT m.snowflake, m.user_id FROM discord_members m
      JOIN users u ON u.id = m.user_id AND u.deleted_at IS NOT NULL
      JOIN space_removals r ON r.user_id = m.user_id AND r.may_return = 0;

DROP VIEW barred_people;
CREATE VIEW barred_people AS
    SELECT snowflake FROM imported_people WHERE is_banned != 0
    UNION ALL
    SELECT p.snowflake FROM imported_people p JOIN space_removals r ON r.user_id = p.user_id
    UNION ALL
    SELECT m.snowflake FROM discord_members m JOIN space_removals r ON r.user_id = m.user_id
    UNION ALL
    SELECT b.snowflake FROM ban_covered_people b JOIN space_removals r ON r.user_id = b.user_id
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
