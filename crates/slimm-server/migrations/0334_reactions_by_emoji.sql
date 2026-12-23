-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Every reaction with one emoji, which renaming it has to find.
CREATE INDEX reactions_emoji ON reactions(emoji);

-- Reactions still to be moved from one key to another, a few at a time and oldest order first.
-- Without a new key the ones older than `before` are dropped: what is left of an emoji that is
-- gone, when another takes its name.
CREATE TABLE reaction_moves (
    id INTEGER PRIMARY KEY,
    old_key TEXT NOT NULL,
    new_key TEXT,
    before INTEGER NOT NULL
) STRICT;
