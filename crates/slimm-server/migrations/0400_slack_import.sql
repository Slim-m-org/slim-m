-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A copy can come from the export file of a Slack workspace as well (decision 0163). It uses the
-- tables of the Discord import, whose names stay; `origin` says where something is from.

ALTER TABLE discord_imports ADD COLUMN origin TEXT NOT NULL DEFAULT 'discord' CHECK (origin IN ('discord', 'slack'));
ALTER TABLE imported_people ADD COLUMN origin TEXT NOT NULL DEFAULT 'discord' CHECK (origin IN ('discord', 'slack'));

-- The export of a copy that is not over. The file lies in the media directory while it arrives,
-- and its index until the copy ends; this row goes with it.
CREATE TABLE slack_exports (
    import_id BLOB PRIMARY KEY REFERENCES discord_imports(id) ON DELETE CASCADE,
    file_name TEXT NOT NULL,
    size      INTEGER NOT NULL CHECK (size > 0),
    -- What it holds, once it was read.
    summary   TEXT CHECK (summary IS NULL OR json_valid(summary))
) STRICT;

-- One member can be one person of each origin.
DROP VIEW discord_people;
CREATE TABLE discord_vouched_by_origin (
    snowflake  INTEGER PRIMARY KEY,
    user_id    BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    origin     TEXT NOT NULL DEFAULT 'discord' CHECK (origin IN ('discord', 'slack')),
    UNIQUE (user_id, origin)
) STRICT;
INSERT INTO discord_vouched_by_origin (snowflake, user_id, created_at)
    SELECT snowflake, user_id, created_at FROM discord_vouched;
DROP TABLE discord_vouched;
ALTER TABLE discord_vouched_by_origin RENAME TO discord_vouched;

-- Which member is who among the copied people. A link proves who somebody is on Discord, so it
-- says more there than an administrator does; nothing but an administrator says it for Slack.
CREATE VIEW discord_people AS
    SELECT user_id, external_id FROM linked_accounts WHERE provider = 'discord'
    UNION ALL
    SELECT v.user_id, CAST(v.snowflake AS TEXT) FROM discord_vouched v
     WHERE v.origin = 'slack'
        OR (NOT EXISTS (SELECT 1 FROM linked_accounts l WHERE l.provider = 'discord' AND l.user_id = v.user_id)
            AND NOT EXISTS (SELECT 1 FROM linked_accounts l
                             WHERE l.provider = 'discord' AND l.external_id = CAST(v.snowflake AS TEXT)));
