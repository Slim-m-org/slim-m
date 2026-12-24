-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Whether the end of a poll was announced, so that one which runs out by
-- itself is told exactly once, also after a restart. Polls that are over
-- when this arrives count as told.
ALTER TABLE polls ADD COLUMN end_told INTEGER NOT NULL DEFAULT 0
    CHECK (end_told IN (0, 1));

UPDATE polls SET end_told = 1
WHERE close_at IS NOT NULL
  AND close_at <= CAST(unixepoch('subsec') * 1000 AS INTEGER);

CREATE INDEX polls_ends_to_tell ON polls(close_at)
    WHERE end_told = 0 AND close_at IS NOT NULL;
