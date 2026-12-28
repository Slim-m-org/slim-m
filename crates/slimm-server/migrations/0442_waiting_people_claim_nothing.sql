-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Somebody who waits to be let in becomes no copied person before they are in (decision 0172).

DROP VIEW barred_members;
CREATE VIEW barred_members AS
    SELECT user_id FROM trial_accounts
    UNION ALL
    SELECT user_id FROM space_removals
    UNION ALL
    SELECT user_id FROM pending_members WHERE held = 1;
