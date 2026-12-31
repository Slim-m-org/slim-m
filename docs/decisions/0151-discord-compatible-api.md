<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0151 - A Discord-compatible bot API beside the native one

Status: accepted
Date: 2026-12-23

## Context

A community that moves here brings its bots along.
Most of them are written for discord, and nobody wants to rewrite them.
slim-m already has its own bot API (decision 0028), and bots that use it should not notice anything.

## Decision

- The server answers discord's REST API at `/api` and `/api/v6` to `/api/v10`, its live connection at `/gateway` and its files at `/cdn`, in the same process.
  A bot written for discord needs its library pointed at the Space's address, and a token of a slim-m bot.
- A call is translated and sent through the native router, so rights, rate limits, the audit log and live events are the native ones.
- The native API does not change for bots that use it.
- Some things differ on purpose, because this server has its own rules:
  - A bot needs to hold every right a member or role holds before it acts on them.
  - Only the owner changes the owner's own roles.
  - Votes in polls are secret, also from the bot that asked.
  - Role colours were the nearest of ten until decision [0176](0176-exact-role-colours.md); a bot now gets back the colour it set, without gradients.
  - There are no stickers, stages or announcement channels.
  - Kick Members also removes people, who come back by signing in (decided by the owner on 2026-12-22).
  - Moving somebody between calls needs Move Members and no higher rank.
  - A bot may write an overwrite that only gives a person something, also for a person above it.
  - Manage Webhooks and Manage Threads can be approved for one bot without the larger right that covers them here.
- The list of what is done, partly done and left out is [operations.md](../discord-compat/operations.md), and the reasons are in [design.md](../discord-compat/design.md).

## Consequences

- There are two bot surfaces to keep working, and the compatible one follows somebody else's description.
- A bot written for discord may meet one of the differences above and behave differently here.
- A new bot is still better off with the native API.
- Whoever runs a server can switch the compatible one off (decision 0156).
