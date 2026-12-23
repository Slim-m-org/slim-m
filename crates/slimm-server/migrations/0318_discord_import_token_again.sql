-- Why a copy waits, by a word the app knows, and which bot its token belongs to.
ALTER TABLE discord_imports ADD COLUMN problem_code TEXT;
ALTER TABLE discord_imports ADD COLUMN application INTEGER;
