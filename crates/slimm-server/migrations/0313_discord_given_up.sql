-- Its messages were deleted here because Discord showed none. When Discord shows them after all, a later copy reads
-- the channel whole and brings them back.
ALTER TABLE discord_channels ADD COLUMN given_up INTEGER NOT NULL DEFAULT 0 CHECK (given_up IN (0, 1));
