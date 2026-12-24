-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The name of an imported account says who it stands for, so hiding people's
-- names has to hide it as well. What it was is kept here for showing it again.
ALTER TABLE imported_people ADD COLUMN username TEXT NOT NULL DEFAULT '';
