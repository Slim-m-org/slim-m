-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The channel an invite was made for. It still lets people into the whole server: bots show the
-- two together, and NULL means none was named.
ALTER TABLE invites ADD COLUMN channel_id BLOB REFERENCES channels(id) ON DELETE SET NULL;

CREATE INDEX invites_channel ON invites (channel_id) WHERE channel_id IS NOT NULL;
