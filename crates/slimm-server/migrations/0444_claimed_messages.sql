-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- How many messages became a member's with a claim, to tell them; null for a claim older than this.
ALTER TABLE imported_people_claims ADD COLUMN messages INTEGER;
