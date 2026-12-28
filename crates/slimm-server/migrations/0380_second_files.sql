-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Which stored files are also in the store of the second place, and which copies may go there.
--
-- Only a server whose commits go to a second host writes here. `at` is the time under which this
-- copy lies in the store, and is written before the file is sent, so no copy is ever forgotten.
-- A row whose file is not wanted any more is told to the store and goes once the store knows.
CREATE TABLE second_files (
    name   TEXT    NOT NULL,
    at     INTEGER NOT NULL,
    -- What was sent; empty until the store has it.
    sha256 BLOB    NOT NULL CHECK (length(sha256) IN (0, 32)),
    PRIMARY KEY (name, at)
) WITHOUT ROWID;
