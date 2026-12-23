-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Pictures that posts through webhooks brought along from Discord, each kept here once. A post
-- names its picture in webhook_message_pictures.
CREATE TABLE discord_post_pictures (
    id        BLOB PRIMARY KEY,
    -- Where Discord has it, by which a later copy knows it again.
    address   TEXT NOT NULL UNIQUE,
    -- What the posts call it.
    name      TEXT NOT NULL UNIQUE,
    stored_at INTEGER NOT NULL
) STRICT;
