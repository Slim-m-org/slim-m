-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- The settings count both kinds of files every few seconds: from this index alone, where the
-- partial ones needed a look at every row. The open ones are still fetched in order of id.
DROP INDEX discord_import_files_open;
DROP INDEX discord_import_files_failed;
CREATE INDEX discord_import_files_state ON discord_import_files(problem, id);
