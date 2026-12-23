-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Which posts show a picture, asked for each picture that is copied or no longer needed.
CREATE INDEX webhook_message_pictures_url ON webhook_message_pictures(url);
