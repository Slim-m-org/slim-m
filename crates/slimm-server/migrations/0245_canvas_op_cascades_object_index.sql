-- SPDX-License-Identifier: AGPL-3.0-only
-- Deleting an erased canvas object cascades into canvas_op_cascades by object_id, which the
-- (channel_id, seq, object_id) primary key cannot seek; without this each deleted row scans the table.
CREATE INDEX IF NOT EXISTS canvas_op_cascades_object ON canvas_op_cascades(object_id);
