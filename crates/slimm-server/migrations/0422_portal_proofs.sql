-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- When a sign-in portal (decision 0166) said who a member is, so that whoever runs the server can
-- look at the links made since a day. It outlives an unlink, and names nobody at the service.

CREATE TABLE portal_proofs (
    user_id   BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    provider  TEXT NOT NULL CHECK (provider IN ('discord', 'slack')),
    proven_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, provider, proven_at)
) STRICT, WITHOUT ROWID;
