-- SPDX-License-Identifier: AGPL-3.0-only
-- The player a bot states for its watch session (docs/decisions/0050): the
-- seek control, the controls a seek bar replaces and the per-title choices.
-- `revision` counts the changes a viewer must re-read, which a position or
-- a pause is not.
ALTER TABLE watch_sessions ADD COLUMN player TEXT;
ALTER TABLE watch_sessions ADD COLUMN revision INTEGER NOT NULL DEFAULT 1;
