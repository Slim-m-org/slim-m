-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Where a bot says it answers, as a JSON list of channel ids; NULL is everywhere it can view.
ALTER TABLE bot_command_registrations ADD COLUMN channels TEXT;
-- Whether a command is listed in the private chat with its bot.
ALTER TABLE bot_commands ADD COLUMN dm INTEGER NOT NULL DEFAULT 1;
