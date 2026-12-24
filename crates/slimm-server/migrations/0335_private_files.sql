-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Until when an upload is on an answer that only one person sees. Such an answer is in memory
-- only, so whatever deletes files has to find it here (decision 0037).
ALTER TABLE attachment_uploaders ADD COLUMN private_until INTEGER NOT NULL DEFAULT 0;
