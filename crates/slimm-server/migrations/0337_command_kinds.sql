-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Which kind of command was run (Discord's number for it), for the line a client
-- writes about it.
ALTER TABLE interactions ADD COLUMN command_kind INTEGER;
