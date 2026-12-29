-- A guest has no password, so a sign-up whose answer was lost can only be repeated by the app
-- that made it: it sends a secret along, and for a few minutes the same secret, name and code
-- answer with a session for the account already made. Only the hash is kept, and it goes with
-- this row when the account gets a password.
ALTER TABLE trial_accounts ADD COLUMN signup_key_hash TEXT;
ALTER TABLE trial_accounts ADD COLUMN signup_key_expires_at INTEGER;
