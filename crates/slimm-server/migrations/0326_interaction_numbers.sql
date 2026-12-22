-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- An interaction's own id is chosen by the client that made it. This one is the server's, and
-- the only one a bot on the Discord-compatible API is told. Null in rows from before it.
ALTER TABLE interactions ADD COLUMN wire_id BLOB;
-- When a typed command reached its bot, so that a repeated send hands over one that did not.
ALTER TABLE interactions ADD COLUMN handed_over_at INTEGER;

CREATE UNIQUE INDEX interactions_wire_id ON interactions(wire_id) WHERE wire_id IS NOT NULL;
