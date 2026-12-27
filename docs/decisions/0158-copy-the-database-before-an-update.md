<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0158 - The database is copied before an update changes it

Status: accepted
Date: 2026-12-24

## Context

Database steps only go forward, and an older server refuses a database holding a step it does not know.
Whoever updated without a fresh backup had no way back.

## Decision

- Before new steps run on a database that is not new, the server writes a copy into `pre-update/` beside it, the database file and its log byte for byte while it holds SQLite's write lock, so an encrypted database gives an encrypted copy and no row gets a new number.
- The log is copied too, because Litestream reads all the time and keeps it from being emptied; SQLite then folds it into the copy.
- The server never closes its own handle on the database file, because closing one drops every lock the process holds on it.
- The copy is written under a temporary name, synced, opened once (its size, and the step it is at) and only then named.
- Every page of a plain copy is checked when somebody goes back, by `restore.py`, not while the server is away.
- A copy that takes over 5 minutes, or is on its way to, is given up like one without room, unless it is `required`.
- The newest two stay, and each is deleted after `SLIMM_PRE_UPDATE_KEEP_DAYS` (14), because a copy still holds what was erased since.
- Without room for the copy and the update together the server warns, alerts the admins and updates anyway; `SLIMM_PRE_UPDATE_COPY=required` stops instead.
- `off` is for a machine whose operator copies the database already.
- `restore.py --before-migration N` takes the copy without any backup.
- The copy of an encrypted database (decision 0157) is checked to be encrypted before it gets its name.
  `restore.py` has no key, so it reads the step from the name and leaves the pages to the server, which refuses a damaged one.
  No checksum is kept, because reading the whole copy once more would keep the server away for longer.
- With a second place for every commit there is no copy, and `restore.py` refuses to put one, or a backup, back there: the second place would bring the newer state back over it, or take the older one for the newest.
  `required` stops the update instead.

## Consequences

- The first start after an update with new steps takes longer: hardly at all where the file system shares blocks, else as long as the disk needs to write the database, and never over 5 minutes by default.
  Measured on 2026-12-24 on an NVMe disk with the compose limits: 3.2 s for 1.2 GB and 8.6 s for 10 GB without shared blocks.
- SQLite's backup API is as fast when bytes really move (4 to 5 s against 4.8 s at 2.4 GB), but shares no blocks and takes unsafe code.
- Going back checks every page first, which took 12 minutes at 10 GB.
- `VACUUM INTO` with a `quick_check` took 26 s at 1 GB and 7 minutes at 10 GB there, which is why it was dropped.
- A database damaged before the update gives a copy with the same damage, which shows only when somebody goes back.
- The container's health check has a start period of 10 minutes, so a long first start is not reported as a failure; a server that hangs is reported that much later, one that crashes is not.
- The copy is on the same disk as the database and holds no media, so it is no replacement for backups.
