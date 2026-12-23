-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- When a webhook's current URL was issued. A removal that revokes a bot's token also
-- revokes the URLs issued to the bot under that token, and `created_at` does not move when
-- a URL is replaced. Existing rows take the last replacement the log still holds.
ALTER TABLE webhooks ADD COLUMN token_issued_at INTEGER NOT NULL DEFAULT 0;
UPDATE webhooks SET token_issued_at = COALESCE(
    (SELECT MAX(l.created_at) FROM moderation_audit_log l
     WHERE l.subject_id = webhooks.user_id AND l.action = 'webhook_rotate'),
    created_at);
