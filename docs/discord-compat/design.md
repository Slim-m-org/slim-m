<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Move my server: how it is built

A Discord admin adds their own bot, the server copies the community over, a two-way link keeps both sides in step, and the community's bots connect here with only the address changed.
This file fixes the points that every part relies on.
Points marked "owner" are built under the recommended answer and stay switchable until the owner decides.

## Where things live

- `crates/slimm-discord`: ids, wire objects, permission and text translation, and limits. No database, no network, so it builds and tests in seconds.
- `crates/slimm-server/src/discord/`: everything that needs the store and the hub. `rest/` (the bot API), `gateway/` (live events), `import/`, `link/` (the two-way link), `voice/`.
- It runs inside the one server process. Nothing extra to install for a self-hoster.
- The native bot API does not change for bots that use it.

## Address

- REST answers at `/api` and `/api/v6` to `/api/v10` (older libraries still ask for 8), all alike, the gateway at `/gateway`, files under `/cdn`. Replacing `https://discord.com` by the Space's address is the whole change.
- The bot token is the slim-m bot token (`Authorization: Bot <token>`).
- Most bots take the address from their library, not from a setting. A small launcher points an unchanged bot here from outside (environment, host names and a local certificate), so the bot's own files stay as they are.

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

- A command belongs to the bot that registered it. Two bots may use one name; `/name@bot` says which, and the composer offers the second one that way.
- Discord's own counts hold: 100 typed commands and 15 of each menu kind, once for the Space and once for everywhere.
- What a client sends and shows for a command is in [client-commands.md](client-commands.md).

## Rules of the bot API

- One path: a call is translated and sent through the native router in the same process. Permission checks, rate limits, the audit log and live events are therefore the native ones, and a bot sees nothing here that it would not see there.
  There is one exception: a channel carries its permission overwrites for every bot that sees the channel, as on Discord, because libraries compute permissions from them. The native API shows them only to those who may manage them.
- A channel the bot cannot see and a channel that never was are the same answer (403, code 50001).
- The permissions of a member, on interactions, members and channels, are computed from the roles and overwrites of the moment. Bits that have no counterpart here follow the nearest one that has.
- The rate limit headers show the native budget that will be charged. A 429 carries `Via`, without which discord.py takes it for a ban by a proxy.
- Every embed that goes out says `"type": "rich"` (JDA). Empty objects inside an embed count as absent. A field name or value of nothing but invisible characters is a spacer, not a mistake.
- READY carries `private_channels` and `relationships` (Discord.Net).
- As on Discord, a bot that speaks version 10 without the message content intent gets no text of messages that neither mention it nor are its own.
- The server pings every connection, because a bot's own heartbeat does not keep every proxy in between awake.
- What Discord has and the native message has not (a green button, the emoji of a control, the text as it was sent) is kept beside the message, so a bot reads back what it wrote.
- A file's address is signed for the bot it was given to and works until the end of the next day, so for one to two days.
  A bot that needs the file later reads the message again, as on Discord.
- A bot may start 1000 sessions a day and 8 within five seconds, and hold 16.
  `/gateway/bot` announces the same numbers.
  The whole member list needs the members intent and is sent once in 30 seconds; without the intent nothing is sent at all, as on Discord.
- An event is read and translated once for all bots that hear of it.
  What depends on the reader is put in for each: the signed file addresses, whether it is mentioned, its own reactions and votes, and which channels it sees.
- A read that goes past the native routes to the store is listed with what checked it in `tests/it_infra/compat_reads_gate.rs`, and a new one fails there until it is.
- `/gateway/bot` is not enough for discord.py, which opens `gateway.discord.gg` by itself. The launcher has to lead that name here too.

## The link

- Runs with the admin's own bot, never a user token. No private messages.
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
