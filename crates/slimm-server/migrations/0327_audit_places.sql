-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Where a deletion or pin happened and how many messages it took, which a bot reading the
-- log is told on Discord. Null in every older row and for acts that have no place.
-- No foreign key on either id: the row outlives the channel and the message.
ALTER TABLE moderation_audit_log ADD COLUMN channel_id BLOB;
ALTER TABLE moderation_audit_log ADD COLUMN message_id BLOB;
ALTER TABLE moderation_audit_log ADD COLUMN amount INTEGER;

-- The admin log is read by time as well, beside the moderation log.
CREATE INDEX admin_audit_log_created_at ON admin_audit_log(created_at DESC, id DESC);
