-- The admin's limit on the Space's own custom emoji; 0 is none, the default.
-- It only refuses new ones: a Space already past it keeps every emoji.
ALTER TABLE space_settings ADD COLUMN custom_emoji_limit INTEGER NOT NULL DEFAULT 0
    CHECK (custom_emoji_limit >= 0);
