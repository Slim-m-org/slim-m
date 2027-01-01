-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Whether hands can be raised in calls (decision 0173). On, as every Space had it before.
ALTER TABLE space_settings ADD COLUMN raised_hands_enabled INTEGER NOT NULL DEFAULT 1
    CHECK (raised_hands_enabled IN (0, 1));
