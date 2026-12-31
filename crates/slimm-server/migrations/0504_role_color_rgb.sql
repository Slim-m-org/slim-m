-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A role's exact colour beside the palette index (0104), which stays as the
-- nearest one for an app or bot that knows only the index.
ALTER TABLE roles
    ADD COLUMN color_rgb INTEGER
    CHECK (color_rgb IS NULL OR color_rgb BETWEEN 0 AND 16777215);
