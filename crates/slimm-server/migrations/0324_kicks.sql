-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A kick is a removal that the member's next sign-in ends by itself. A standing one,
-- which only a moderator lifts, stays 0, and so does every removal made before this.
ALTER TABLE space_removals ADD COLUMN may_return INTEGER NOT NULL DEFAULT 0
    CHECK (may_return IN (0, 1));
