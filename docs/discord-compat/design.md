<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Move my server: how it is built

A Discord server's owner adds a bot, the server copies the community over, a two-way link keeps both sides in step, and the community's bots connect here with only the address changed.
This file fixes the points that every part relies on.
Points marked "owner" are built under the recommended answer and stay switchable until the owner decides.

## Where things live

- `crates/slimm-discord`: ids, wire objects, permission and text translation, and limits. No database, no network, so it builds and tests in seconds.
- `crates/slimm-server/src/discord/`: everything that needs the store and the hub. `rest/` (the bot API), `gateway/` (live events), `import/`, `link/` (the two-way link), `voice/`.
- It runs inside the one server process. Nothing extra to install for a self-hoster.
- The native bot API does not change for bots that use it.

## Address

- REST answers at `/api`, `/api/v9` and `/api/v10`, the gateway at `/gateway`, files under `/cdn`. Replacing `https://discord.com` by the Space's address is the whole change.
- The bot token is the slim-m bot token (`Authorization: Bot <token>`).
- Most bots take the address from their library, not from a setting. A small launcher points an unchanged bot here from outside (environment, host names and a local certificate), so the bot's own files stay as they are.

## Only the server's owner can start a copy

- The owner's rule of 2026-12-22: nobody but the owner of the Discord server may copy it, not even an administrator.
- The Space shows a one-time code. The owner runs the bot's `/move` command in their Discord server with that code, sees which Space address will receive what, and presses the button to agree.
- The command and the button are checked against the server's current `owner_id`, read fresh from Discord, never against a role or permission. Anyone else gets a private refusal, and nothing is read before the owner agreed.
- An agreement covers one server and one Space, and the code runs out after 15 minutes. It ends when the owner runs `/move stop`, the bot is removed or the server changes hands. The walk and the link check it before every start and on every gateway event that touches it.
- The same rule holds when somebody uses a bot of their own.
- It governs this bot. Discord itself lets administrators read their server with other tools.

## The public bot

- "Move to slim-m" is the face of this: one bot that people add, instead of creating their own in the developer portal.
- Its token must never reach a Space that somebody else runs. So the reading side is a part of its own that can run away from the Space and hands over pages and events through one interface; with a bot of their own, a Space runs that same part itself.
- Discord counts limits per bot, 50 requests a second over all servers, so the reading side shares them fairly between moves that run at once.
- Where the public reading side runs, and that it stores nothing, is an open point for the owner.

## Ids

- One rule, `slimm_discord::ids`: snowflake = the UUID's millisecond and its low 22 bits.
- An imported object is stored under a UUID built around its Discord id, so channel, role, user and message ids that a bot has saved keep working, and importing twice finds the same rows.
- A snowflake is looked up by its kind and an index range over one millisecond, then compared. No table with a row per message.
- `discord_id_overrides (kind, snowflake, id)` holds the exceptions and wins over the rule: a person who claimed their Discord account, an id outside Discord's time range, and the second of two objects of one kind that would share a number.
- The everyone role has the Space's own number, and a thread has the number of the message it hangs off, as on Discord.

## Order

- `seq` stays the only order of a channel. An imported channel starts its counter at 2^40.
- New messages, typed here or mirrored, take numbers upwards from there. History is read from newest to oldest and takes numbers downwards, so both can run at once and nothing already placed ever moves.
- 2^40 is safe for JavaScript numbers and leaves a trillion places below.
- A page of history, its place in the walk and its checkpoint are written in one transaction. A stop at any point resumes from the checkpoint.
- The link's start point per channel is fixed before the walk begins: everything after it comes from live events, everything up to it from the walk. After a gap the link first reads what it missed, in order, and only then goes live again.

## People who are not here (owner)

- Recommended and built: each Discord author becomes an account that cannot sign in, marked as imported. It shows their name and picture with a "from Discord" badge and is left out of the member list, mentions and counts.
- Linking the Discord account claims it: the messages move to the real account and the badge goes away.
- A deletion request removes that person's imported words like any member's account deletion, and keeps a block so a later import does not bring them back.

## Slash commands (owner)

- Decision 0031 keeps commands as plain text. A Discord bot expects a structured call that names the caller.
- Recommended and built: only a command registered through the Discord-compatible API sends that call, only to the bot that owns it, when a person runs it. Buttons already tell a bot who pressed them (decision 0037). Native commands stay as they are.

## The link

- Runs with the public bot or the owner's own bot, never a user token. No private messages.
- Messages from slim-m are posted through a webhook with the author's name and picture. Everything the link itself wrote is known by webhook id, own bot id and stored pair, and is never sent back.
- Edits, deletes, reactions, pins and channel changes follow through the stored pair. A delete on either side always wins.

## Voice

- Discord's voice gateway and its UDP protocol end in this server, which joins the LiveKit room for the bot. End-to-end encryption is answered with version 0, which libraries accept.

## How it is checked

- Every reply and event of the bot API is validated against Discord's published description in the tests.
- Made-up servers and the bots tried while building find bugs. The score comes from a separate agent with 30 bots, one real server and recordings that the builders never see (`~/.slimm-scratch/move-sealed` is off limits to everyone else).

## Rules for this branch

- Work stays on `feat/move-my-server`. Merging and releasing is the owner's step.
- Migrations on this branch are numbered from 0300 and renumbered once at the end. Import 0300-0319, bot API 0320-0339, link 0340-0359, voice 0360-0369.
