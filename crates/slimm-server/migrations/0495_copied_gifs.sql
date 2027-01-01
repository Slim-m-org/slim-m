-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- A link to a gif was a short silent video on Discord. A copied message has that video as a file,
-- marked with the link it stands for, so that an app plays it in place of the bare link.
-- The size is kept because the row must not jump when the video is there.
ALTER TABLE message_attachments ADD COLUMN gif_link TEXT;
ALTER TABLE message_attachments ADD COLUMN gif_width INTEGER CHECK (gif_width > 0);
ALTER TABLE message_attachments ADD COLUMN gif_height INTEGER CHECK (gif_height > 0);

-- `gif_elsewhere` is where the gif's own service has it, for when Discord's copy is gone.
ALTER TABLE discord_import_files ADD COLUMN gif_link TEXT;
ALTER TABLE discord_import_files ADD COLUMN gif_width INTEGER CHECK (gif_width > 0);
ALTER TABLE discord_import_files ADD COLUMN gif_height INTEGER CHECK (gif_height > 0);
ALTER TABLE discord_import_files ADD COLUMN gif_elsewhere TEXT;

-- Gifs are small and come before the large files.
CREATE INDEX discord_import_files_gifs ON discord_import_files(id)
    WHERE gif_link IS NOT NULL AND problem IS NULL;
