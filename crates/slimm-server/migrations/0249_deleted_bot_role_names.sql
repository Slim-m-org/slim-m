-- SPDX-License-Identifier: AGPL-3.0-only
-- Account deletion looks up the admin log's named lines by what they are about.
CREATE INDEX admin_audit_log_named ON admin_audit_log(target_id)
    WHERE json_extract(detail, '$.name') IS NOT NULL;

-- Bots deleted before left their own role behind under their name; only one nobody holds is renamed.
CREATE TEMP TABLE deleted_bot_roles AS
SELECT r.id, lower(substr(hex(r.id), 1, 8) || '-' || substr(hex(r.id), 9, 4) || '-'
    || substr(hex(r.id), 13, 4) || '-' || substr(hex(r.id), 17, 4) || '-' || substr(hex(r.id), 21)) AS uuid
FROM roles r
WHERE r.managed_bot_id IS NULL AND r.is_everyone = 0 AND r.is_bots_role = 0
  AND NOT EXISTS (SELECT 1 FROM member_roles m WHERE m.role_id = r.id);

DELETE FROM deleted_bot_roles WHERE NOT EXISTS (
    SELECT 1 FROM moderation_audit_log a JOIN users u ON u.id = a.subject_id
    WHERE u.deleted_at IS NOT NULL AND a.action IN ('bot_create', 'bot_permission_grant')
      AND a.reason LIKE 'role ' || deleted_bot_roles.uuid || ' %');

-- A name that somebody typed for the role by hand is theirs to keep.
DELETE FROM deleted_bot_roles WHERE EXISTS (
    SELECT 1 FROM admin_audit_log l JOIN roles r ON r.id = deleted_bot_roles.id
    WHERE l.target_id = deleted_bot_roles.uuid AND l.action GLOB 'role.*'
      AND json_extract(l.detail, '$.name') = r.name);

UPDATE admin_audit_log SET detail = json_remove(detail, '$.name')
WHERE json_extract(detail, '$.name') IS NOT NULL AND action GLOB 'role.*'
  AND target_id IN (SELECT uuid FROM deleted_bot_roles);

UPDATE roles SET name = 'Bot' WHERE id IN (SELECT id FROM deleted_bot_roles);

DROP TABLE deleted_bot_roles;
