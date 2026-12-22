-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Who a moderator has muted or deafened in every call until it is lifted. Apart from
-- member_timeouts because it has no end of its own and takes nothing away outside calls.
CREATE TABLE voice_silences (
    user_id  BLOB PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    muted    INTEGER NOT NULL CHECK (muted IN (0, 1)),
    deafened INTEGER NOT NULL CHECK (deafened IN (0, 1)),
    set_by   BLOB REFERENCES users(id) ON DELETE SET NULL,
    set_at   INTEGER NOT NULL,
    CHECK (muted OR deafened)
) STRICT, WITHOUT ROWID;

CREATE INDEX voice_silences_set_by ON voice_silences(set_by) WHERE set_by IS NOT NULL;
