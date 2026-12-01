-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Canvas frames (decision 0145): which frame each object sits in.
-- Derived from the member's `props.frame_id` on place and edit; the props stay the source of truth.
-- The side table exists so a drop can walk a frame's ancestors and count its subtree by index.
CREATE TABLE canvas_frame_members (
    object_id BLOB NOT NULL PRIMARY KEY REFERENCES canvas_objects(id) ON DELETE CASCADE,
    frame_id  BLOB NOT NULL REFERENCES canvas_objects(id) ON DELETE CASCADE
) STRICT, WITHOUT ROWID;

CREATE INDEX canvas_frame_members_frame ON canvas_frame_members(frame_id);
