<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0160 - The Discord-compatible API is made on first use

Status: accepted
Date: 2026-12-24

## Context

Most Spaces never have a bot written for discord and never copy a server.
Since the compatible API (decision 0151) came, each of them paid for it: its routes were made at the start, twelve times over, and its tables were asked at the start, on every message and on every page.

## Decision

- While a Space has no bot, no webhook and never had a copy, nothing of the API is made or running.
  A call to it costs one look into the database and is refused: 401 at `/api` and `/gateway`, 404 at `/cdn`.
- The first call after that makes the routes, once for all version prefixes, and gives old places and roles that share a number one of their own before anything is answered.
  No restart is needed, and no event is lost: a bot hears of what happens from the moment its session starts, and that is such a call.
- The jobs that go on with a copy, remove one or end a forgotten one start with the first copy, or with the server if there ever was one.
- `/version` still lists `discord_api`, because it says what the server can do.
  It is found by the route for `/gateway`, which exists without the rest.
- Every route shares one set of services instead of holding a copy.
- A layout, a webhook's picture and the command behind a message are only looked for once any message has one, and never for a message that was just sent without.

## Numbers

The static musl build with four processors, a Space of five people, 30 seconds after the start, middle of three runs, in MiB.
"Main" is the build before this change.

| | 0.128.0 | main | this |
|---|---|---|---|
| Private memory | 16.5 | 25.0 | 14.7 |
| Resident memory | 34.0 | 46.7 | 35.2 |
| Each of four servers on one host, shared pages split among them | 20.8 | 30.7 | 19.8 |

- `SLIMM_DISCORD_API=off` comes to about the same, 14.3 private.
- The first call of a bot makes the API for about 0.6 MiB.
  Before, every start paid for it.
- Of the live heap at rest, 12.3 MiB before and 2.2 now, nearly all of the difference was the routes: each held a copy of every service, which 0.128.0 had too, for fewer routes.
- Resident memory stays 1.2 above 0.128.0 because more of the larger binary is mapped, 20.6 against 17.5.
  Those pages are clean, and all servers on a host that run the same binary share them.
- The largest known part of what is left is SQLite, about 5 of the 14.7: each of up to eight connections holds the schema, 0.65 MiB with 229 tables against 0.53 with 187.
  The live heap takes 2.2, and the rest is what the allocators keep.

Statements of a typical call with three people watching (a cache that runs out or a sweep in between adds some):

| | 0.128.0 | main | this |
|---|---|---|---|
| Sending plain words | 33 | 42 | 30 |
| Editing them | 73 | 79 | 76 |
| A page of messages | 29 | 33 | 31 |

## Why fewer statements give the same answers

| No longer asked on its own | Why the answer cannot change |
|---|---|
| Four reads for whether a message's number is free | One statement reads the same rows with the same limits, in the same transaction. |
| Whether a bot's message would reopen a full, archived thread | The statement that counts up the sequence says whether the sender and the thread are such, and only then the rest is asked. It holds the write lock, and a refusal rolls the count back. |
| The newest message and the end of the copied history before a read marker moves | Both are read inside the statement that writes the marker, so nothing can come between. |
| The layout of a message just sent without one | Nobody can have given it one: a layout is stored by its sender, after the message, in the same call. |
| Webhook name and picture, module, re-post, layout and command for those who watch plain words | The sender's own call knows that it stored none of them. A post of a module, a webhook, a poll or an app does not say it is plain and is looked up as before. |
| Layout, picture and command for a page or an edit where no message has any | One statement asks whether the three tables have a row. Only a yes is remembered, so no write has to tell. |
| The channel of a thread, a second time | It is the row read just before. |

## Consequences

- The first call of the first bot takes a little longer than the next.
- Before a Space has a bot, a library pointed at it gets a 401 where it got the address of the gateway.
- What is made stays until the server restarts, also when the last bot goes.
- A new part of the API belongs behind the same door (`discord/first_use.rs`), and a new table only bots write belongs in `Store::has_bot_marks` before a page of messages asks for it.
