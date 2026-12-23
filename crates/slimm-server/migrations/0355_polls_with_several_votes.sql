-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Polls where everybody may pick several options. As on a ranked poll, a
-- voter keeps one poll_votes row (their first pick in option order) and every
-- pick is a poll_rankings row under it, so clearing a vote takes all of them.
-- Counting such a poll reads poll_rankings, which the index is for.
ALTER TABLE polls ADD COLUMN multiple INTEGER NOT NULL DEFAULT 0
    CHECK (multiple IN (0, 1) AND NOT (multiple = 1 AND ranked = 1));

CREATE INDEX poll_rankings_by_option ON poll_rankings(message_id, position);
