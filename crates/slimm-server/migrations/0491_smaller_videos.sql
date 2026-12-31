-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Videos are made smaller in the same pass as pictures, as its second step (decision 0180).
--
-- `kinds`: 1 for pictures, 2 for videos, 3 for both, one after the other.
ALTER TABLE make_smaller ADD COLUMN kinds INTEGER NOT NULL DEFAULT 1 CHECK (kinds IN (1, 2, 3));
-- Nobody pressed a button: the videos of a copied server whose files were to be optimized. Those
-- are the ones with `looked_at` at 1.
ALTER TABLE make_smaller ADD COLUMN only_new INTEGER NOT NULL DEFAULT 0 CHECK (only_new IN (0, 1));
