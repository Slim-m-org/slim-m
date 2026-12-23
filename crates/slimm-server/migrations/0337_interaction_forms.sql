-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Whether the app a press came from can draw a form with more than text fields,
-- and which kind of command was run (Discord's number for it).
ALTER TABLE interactions ADD COLUMN rich_forms INTEGER NOT NULL DEFAULT 0;
ALTER TABLE interactions ADD COLUMN command_kind INTEGER;
