-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- How many messages of a channel a copy has read a second time, for the time that is left:
-- a later copy reads all of them again, because Discord tells of an edit in no other way.
ALTER TABLE discord_channels ADD COLUMN again INTEGER NOT NULL DEFAULT 0;
