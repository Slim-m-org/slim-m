-- SPDX-License-Identifier: AGPL-3.0-only
-- Whose upload a kept original is. An attachment row is shared by content hash, so
-- two members' photos that compress to the same bytes share one row; the original
-- kept beside it is the first uploader's and must be served as theirs. A row with
-- several uploaders and no way to tell stays NULL, which no one is served.
ALTER TABLE attachments ADD COLUMN original_uploaded_by BLOB NULL
    REFERENCES users(id) ON DELETE SET NULL;

UPDATE attachments
SET original_uploaded_by = (
    SELECT u.uploaded_by FROM attachment_uploaders u WHERE u.sha256 = attachments.sha256
)
WHERE original_size > 0
  AND (SELECT COUNT(*) FROM attachment_uploaders u WHERE u.sha256 = attachments.sha256) = 1;
