-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The id of a webhook that is gone. Its messages and the log hold only its account, and a bot on
-- the Discord-compatible API knows a webhook by the number that stands for this id.
CREATE TABLE retired_webhooks (
    webhook_id BLOB PRIMARY KEY NOT NULL,
    user_id BLOB NOT NULL UNIQUE REFERENCES users(id) ON DELETE CASCADE
) WITHOUT ROWID;

-- A trigger, because more than one path deletes webhooks.
CREATE TRIGGER webhooks_retire AFTER DELETE ON webhooks BEGIN
    INSERT OR IGNORE INTO retired_webhooks (webhook_id, user_id) VALUES (OLD.id, OLD.user_id);
END;
