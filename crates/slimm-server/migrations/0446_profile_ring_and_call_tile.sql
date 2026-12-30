-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Whether a profile card draws the ring in its owner's colour, and what their call tile stands on.
-- NULL is "never chose", so nobody is given a choice here: the ring is on and the tile is the banner.
ALTER TABLE users
    ADD COLUMN profile_ring INTEGER
    CHECK (profile_ring IS NULL OR profile_ring IN (0, 1));
ALTER TABLE users
    ADD COLUMN call_tile TEXT
    CHECK (call_tile IS NULL OR call_tile IN ('banner', 'color', 'plain'));
-- The colour of a 'color' tile, kept while the tile is something else; NULL is the profile colour.
ALTER TABLE users
    ADD COLUMN call_tile_rgb INTEGER
    CHECK (call_tile_rgb IS NULL OR call_tile_rgb BETWEEN 0 AND 16777215);
