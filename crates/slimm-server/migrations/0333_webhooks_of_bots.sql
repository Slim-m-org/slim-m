-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Set on a webhook a bot made through the Discord-compatible API. It posts for as long as that bot,
-- `created_by`, could post itself, whoever gave it the address it has now.
ALTER TABLE webhooks ADD COLUMN is_for_bot INTEGER NOT NULL DEFAULT 0 CHECK (is_for_bot IN (0, 1));
