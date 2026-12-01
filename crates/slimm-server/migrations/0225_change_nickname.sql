-- SPDX-License-Identifier: AGPL-3.0-only
-- CHANGE_NICKNAME (1 << 22): set or clear your own space nickname (decision 0144).
-- Granted to every existing @everyone role so nobody loses a right they had implicitly.
UPDATE roles SET permissions = permissions | 4194304 WHERE is_everyone = 1;
