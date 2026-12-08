-- SPDX-License-Identifier: AGPL-3.0-only
-- Account deletion clears a kept original's owner, so look it up by owner.
CREATE INDEX idx_attachments_original_uploaded_by ON attachments(original_uploaded_by)
    WHERE original_uploaded_by IS NOT NULL;
