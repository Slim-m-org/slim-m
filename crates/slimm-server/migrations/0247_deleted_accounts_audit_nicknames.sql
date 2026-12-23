-- SPDX-License-Identifier: AGPL-3.0-only
-- A closed account keeps no nickname; earlier closures left them as the reason on its audit lines.
UPDATE moderation_audit_log SET reason = NULL
WHERE action = 'nickname_set' AND reason IS NOT NULL
  AND subject_id IN (SELECT id FROM users WHERE deleted_at IS NOT NULL);

-- Account deletion looks these rows up by room name and by reported message.
CREATE INDEX moderation_audit_log_voice_kick ON moderation_audit_log(reason)
    WHERE action = 'voice_kick';
CREATE INDEX reports_message_snapshot ON reports(subject_id)
    WHERE subject_kind = 'message' AND snapshot IS NOT NULL;
