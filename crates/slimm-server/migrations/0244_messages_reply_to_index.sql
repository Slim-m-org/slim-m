-- SPDX-License-Identifier: AGPL-3.0-only
-- Replies are looked up by the message they answer (web app message sweep, reply counts).
-- Partial: most messages are not replies, so the index stays small on a large database.
CREATE INDEX IF NOT EXISTS messages_reply_to ON messages(reply_to_id) WHERE reply_to_id IS NOT NULL;
