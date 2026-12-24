<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0156 - `SLIMM_DISCORD_API=off` closes the compatible API

Status: accepted
Date: 2026-12-23

## Context

The compatible API is a second surface, and not every server wants bots written for discord.

## Decision

- It is on unless `SLIMM_DISCORD_API=off` is set.
- Off closes `/api`, `/gateway` and `/cdn`, and the app hides what is for such bots.
- Copying a discord server and linking accounts do not depend on it.
- Any value other than on or off stops startup.

## Consequences

- A server with it off serves no route of the compatible API.
- Pictures that those bots linked under `/cdn` stop showing while it is off.
