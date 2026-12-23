-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A bot written for Discord keeps emoji of its own beside the Space's. Such a row names the bot in
-- `bot_id` and what the bot calls it in `bot_name`. `name` stays what text and reactions hold: it
-- is made by the server and hard to guess, so nobody's own words turn into a bot's picture.
ALTER TABLE custom_emoji ADD COLUMN bot_id BLOB REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE custom_emoji ADD COLUMN bot_name TEXT;

CREATE UNIQUE INDEX custom_emoji_of_bot ON custom_emoji(bot_id, bot_name) WHERE bot_id IS NOT NULL;
