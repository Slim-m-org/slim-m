<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0158 - The database is copied before an update changes it

Status: accepted
Date: 2026-12-24

## Context

Database steps only go forward, and an older server refuses a database holding a step it does not know.
Whoever updated without a fresh backup had no way back.

## Decision

- Before new steps run on a database that is not new, the server writes a copy into `pre-update/` beside it, with `VACUUM INTO` on its own connection, so an encrypted database gives an encrypted copy.
- The copy is written under a temporary name, synced, checked (`quick_check`, and the step it is at) and only then named.
- The newest two stay, and each is deleted after `SLIMM_PRE_UPDATE_KEEP_DAYS` (14), because a copy still holds what was erased since.
- Without room for the copy and the update together the server warns, alerts the admins and updates anyway; `SLIMM_PRE_UPDATE_COPY=required` stops instead.
- `off` is for a machine whose operator copies the database already.
- `restore.py --before-migration N` takes the copy without any backup.

## Consequences

- The first start after an update with new steps takes longer, by the time it takes to write the whole database and check the copy.
  Measured on 2026-12-24 on an NVMe disk with the compose limits: 26 s at 1 GB and 7 minutes at 10 GB.
- The container's health check has a long start period, so a long first start is not reported as a failure.
- The copy is on the same disk as the database and holds no media, so it is no replacement for backups.
