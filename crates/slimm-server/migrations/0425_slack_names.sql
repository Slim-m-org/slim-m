-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The name of the workspace a linked Slack account is of (decision 0169). Only for showing to the
-- member who linked it; null for other providers and for links made before this.

ALTER TABLE linked_accounts ADD COLUMN workspace TEXT CHECK (workspace IS NULL OR length(workspace) <= 64);
ALTER TABLE link_handoffs ADD COLUMN workspace TEXT CHECK (workspace IS NULL OR length(workspace) <= 64);
