-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- What Discord shows nothing of is only counted while a copy runs: whether so little is gone that
-- nobody has to be asked is known when all channels were read.
ALTER TABLE discord_gone ADD COLUMN is_asked INTEGER NOT NULL DEFAULT 1 CHECK (is_asked IN (0, 1));
-- Everything said up to then stays for good: somebody answered that, and asked is only about more.
ALTER TABLE discord_gone ADD COLUMN kept_to INTEGER;
