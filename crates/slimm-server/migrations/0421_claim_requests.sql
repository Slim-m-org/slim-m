-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- "This was me": a member asks for a copied account and any administrator answers, whenever they
-- have time (decision 0165). It never comes to be by itself.

CREATE TABLE imported_claim_requests (
    id          BLOB PRIMARY KEY CHECK (length(id) = 16),
    member_id   BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    imported_id BLOB NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    -- `gone`: somebody else is that person now, or they were erased. The answered ones are kept
    -- until the member has seen them, and `closed` ones for a while to count a member's requests.
    state       TEXT NOT NULL DEFAULT 'waiting'
                CHECK (state IN ('waiting', 'accepted', 'declined', 'gone', 'closed')),
    created_at  INTEGER NOT NULL
) STRICT;
CREATE UNIQUE INDEX imported_claim_requests_open ON imported_claim_requests(member_id) WHERE state != 'closed';
CREATE INDEX imported_claim_requests_member ON imported_claim_requests(member_id, created_at);
CREATE INDEX imported_claim_requests_imported ON imported_claim_requests(imported_id);
