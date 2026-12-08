-- SPDX-License-Identifier: AGPL-3.0-only
-- When each account was last connected, in Unix milliseconds, stamped as its
-- last live connection closes. Null for an account that has not connected
-- since this column existed; readers fall back to the newest device sign-in.
ALTER TABLE users ADD COLUMN last_online_at INTEGER;
