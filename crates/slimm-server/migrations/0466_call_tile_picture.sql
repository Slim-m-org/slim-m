-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A picture of its own for a member's call tile, apart from their banner (decision 0074).
-- call_tile has a CHECK for three words, and SQLite widens one only by rebuilding users, the table
-- everything else points at. So the fourth choice is a mark of its own beside the word 'banner',
-- and two added columns leave every row of users as it was.
-- The picture is kept while the tile is something else. NULL is "no picture"; the value is its
-- version, as banner_updated_at is, and the bytes are in the avatar directory.
ALTER TABLE users ADD COLUMN call_tile_picture_updated_at INTEGER;
ALTER TABLE users
    ADD COLUMN call_tile_picture_chosen INTEGER
    CHECK (call_tile_picture_chosen IS NULL OR call_tile_picture_chosen IN (0, 1));
