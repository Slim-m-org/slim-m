-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The size a stored video is shown at, read once from its header: in pixels, turned upright and
-- with square pixels. One row per blob, dropped with it. A row without a size is a file whose
-- header does not say, so that it is not read again.
CREATE TABLE attachment_video_sizes (
    sha256 BLOB PRIMARY KEY REFERENCES attachments(sha256) ON DELETE CASCADE,
    width  INTEGER CHECK (width > 0),
    height INTEGER CHECK (height > 0),
    CHECK ((width IS NULL) = (height IS NULL))
) STRICT, WITHOUT ROWID;
