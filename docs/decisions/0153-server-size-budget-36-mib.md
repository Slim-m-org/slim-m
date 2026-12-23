<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0153 - The server binary's size budget is 36 MiB

Status: accepted
Date: 2026-12-23

## Context

The budget was 30 MiB.
The discord import and the compatible API took the glibc build to 33,198,352 bytes, after cuts that are listed in [dependencies.md](../dependencies.md).

## Decision

`server-ci` fails a release binary past 36 MiB (the owner, 2026-12-23).

## Consequences

- There is room for the import and the bot API inside the one server process.
- Raising it again is a new decision, made with the growth that asks for it.
