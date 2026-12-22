-- SPDX-License-Identifier: AGPL-3.0-only
-- A closed account keeps no connection time; earlier closures left one on the tombstone.
UPDATE users SET last_online_at = NULL WHERE deleted_at IS NOT NULL AND last_online_at IS NOT NULL;
