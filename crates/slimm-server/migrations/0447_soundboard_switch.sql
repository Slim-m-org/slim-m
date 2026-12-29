-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Whether clips can be played into calls (decision 0173). On, as every Space had it before.
ALTER TABLE space_settings ADD COLUMN soundboard_enabled INTEGER NOT NULL DEFAULT 1
    CHECK (soundboard_enabled IN (0, 1));
