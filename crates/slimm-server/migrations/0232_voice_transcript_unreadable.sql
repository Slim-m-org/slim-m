-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Whether a voice clip was given up on because its bytes could not be read (a missing
-- file, or a sealed one the key could not open) rather than because the listener kept
-- failing it. Only such a clip is tried again when a restart finds it reads now, so a
-- clip the listener cannot transcribe is never retried by every deploy.
ALTER TABLE attachment_transcripts ADD COLUMN unreadable INTEGER NOT NULL DEFAULT 0
    CHECK (unreadable IN (0, 1));
