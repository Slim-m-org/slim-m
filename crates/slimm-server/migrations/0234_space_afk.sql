-- SPDX-License-Identifier: AGPL-3.0-only
-- The AFK timeout: how many minutes a member may sit in a call without
-- speaking (0 is off), what happens then, and the voice channel a move goes
-- to. Only the invariants are CHECKs; the settable range is enforced in Rust
-- so it can move without a migration.
ALTER TABLE space_settings ADD COLUMN afk_timeout_minutes INTEGER NOT NULL DEFAULT 0
    CHECK (afk_timeout_minutes >= 0);
ALTER TABLE space_settings ADD COLUMN afk_action TEXT NOT NULL DEFAULT 'disconnect'
    CHECK (afk_action IN ('disconnect', 'move'));
ALTER TABLE space_settings ADD COLUMN afk_channel_id BLOB REFERENCES channels(id) ON DELETE SET NULL;
