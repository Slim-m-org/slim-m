# Internals

How and why individual modules work the way they do, moved out of their doc comments so the code keeps a short why.
Each section names its file; decision records in `decisions/` hold the choices themselves.

## Upload content types

`crates/slimm-server/src/media/content_type.rs`

The upload content-type allowlist: which label an attachment is stored under, decided from the bytes alone, and whether that type is safe to render inline in a browser.

An attachment matching none of it is still accepted, as [`GENERIC_BINARY`]: a forced download that no browser is ever asked to render, exactly as inert as the zip and `text/plain` entries below.
Only avatars, icons, emoji and other pictures require a match.

Never derived from a filename extension or a client-declared Content-Type header: both are attacker-controlled input, and trusting either is what would turn this into a stored-XSS vector (a client claiming `image/png` or naming a file `photo.png` cannot talk its way into being served as `text/html` or `image/svg+xml` by any means, because neither is ever checked - only the bytes are, against a fixed allowlist that contains neither).

### The `text/plain` fallback, and why it is safe to add

Source files, logs, csv, json and yaml have no magic bytes at all, so the only way to admit them is a last-resort heuristic tried after every real signature has failed to match: valid UTF-8, and every character is either tab, newline, carriage return, or not a Unicode control character (which also excludes NUL, since NUL is itself a control character).
This is deliberately loose - it is a filter for "plausibly readable text", not a format detector - and three things follow from that looseness, each checked rather than assumed.

An HTML or SVG file is entirely printable ASCII/UTF-8 text and passes this check, so it is stored and later served as `text/plain`.
That is inert: `is_inline` never marks `text/plain` inline, so `serve` (`http/attachments.rs`) always sends `Content-Disposition: attachment` for it, which forces a save-file dialog in every browser tested rather than a render, and `X-Content-Type-Options: nosniff` on top means the browser is additionally forbidden from second-guessing the declared type and rendering it anyway.
Confirmed by tracing the real handler, not assumed: `serve` derives `disposition_kind` from `is_inline(content_type)` with no branch that could make `text/plain` inline, and `nosniff` is set unconditionally on every response the function builds.

A UTF-16 file (or any binary that happens to contain only printable ASCII) can be misclassified.
Checked against the real sniffer rather than assumed, and one genuine surprise came out of that check: BOM-less UTF-16 text (either endianness) is refused outright, since the NUL byte every ASCII-range code unit carries is a control character this scan does not admit, and a UTF-16BE BOM (`\xFE\xFF`) is refused the same way because it is not valid UTF-8 at all.
A UTF-16LE BOM (`\xFF\xFE`) is the one real collision, and it is not with this check: those same two bytes also satisfy `is_mp3`'s frame-sync heuristic below, so a UTF-16LE file is stored as `audio/mpeg` rather than `text/plain` - a wrong label, not a hole, since `audio/mpeg` is exactly as inert a forced download as `text/plain` is.

**This residual is real, not just theoretical, even after `is_mp3` was tightened to validate the frame header's reserved fields rather than trusting the sync bits alone (see `is_valid_mpeg_frame_header`).** Checked, not assumed: the BOM itself fixes the header's version and layer fields to non-reserved MPEG1/Layer-I values regardless of file content (`0xFE`'s own bits decode that way), so the tightened check's only remaining power over a UTF-16LE file rests entirely on the first content byte's bitrate and sampling-rate bits.
Measured over all 256 byte values, 180 (about 70%) still pass; over printable ASCII specifically, 72 of 95 still pass.
So most real UTF-16LE text - `[0xFF, 0xFE, b'h', 0, b'i', 0]` among them - still sniffs as `audio/mpeg`, not `text/plain`, after this change.
The tightening is a real improvement against arbitrary binary; it does not close this specific collision, and that is stated here rather than left to be rediscovered.

A binary format that never happens to emit a NUL or a control byte is the remaining general gap, and the failure mode is the same as above: a wrong label on a forced download, never rendering or execution, so it is accepted rather than chased.

Whether admitting this fallback turns the allowlist into "almost anything" in practice: yes, for the specific class of bytes that are valid, mostly-printable UTF-8, and that is the point - it is exactly the reference-material class the owner asked to widen, and the type it maps everything in that class to (`text/plain`, forced download) has no rendering surface for any of it to exploit.
The allowlist is still a real boundary against everything outside that class: arbitrary binary, and anything carrying a control byte a text editor would not expect.

### Video and audio are never inline

The client has no player and falls through to a download tile for anything outside its own explicit inline-image list (`inlineImageTypes` in `attachment_view.dart`), so marking a video or audio type inline here would only widen what a browser is asked to render, for no client-visible benefit.
Revisit once the client actually has a player.

### docx/xlsx/odt are zip containers too, and are not disambiguated

Telling an Office or OpenDocument file apart from a plain zip needs reading the archive's central directory for a marker entry, and a zip served as a forced download with `nosniff` has no rendering surface either way, whatever the original file actually was - so all of them are simply `application/zip`.

## WebSocket memory admission

`crates/slimm-server/src/hub/memory_guard.rs`

Admission control for memory: refuses a new WebSocket connection when the process is close to its cgroup memory ceiling, the same way [`super::Hub`] already refuses one once its own connection ceiling is reached.
This only ever gates admission of a *new* connection; nothing here touches one already open.

A capacity study found no equivalent protection for memory: holding 1024 connections costs about 164 MB, but the process was OOM-killed by the kernel in under a second at a 144 MB cgroup ceiling, after silently accepting 879-976 connections it could not afford.
Every send afterwards failed with connection refused and nothing was delivered.
This guard closes that gap.

### Discovering the limit

Cgroup v2 (`memory.max`, `memory.current`, `memory.stat`, directly under `/sys/fs/cgroup` inside a cgroup namespace - verified on the production host) is tried first, since that is what Docker sets and what the kernel actually enforces.
Cgroup v1 (`/sys/fs/cgroup/memory/memory.limit_in_bytes` and friends) is a fallback for older hosts.
`SLIMM_MEMORY_LIMIT_BYTES` overrides the discovered limit outright, for a deployment where the cgroup is not visible to this process.
If no limit is discoverable by either means, [`MemoryGuard::admit`] always admits: a bare-metal self-host with no configured ceiling behaves exactly as it did before this guard existed.

### Choosing the usage signal

`memory.current` includes page cache, most of which the kernel reclaims for free under pressure; comparing it against the limit directly would refuse connections on a server that has simply read a lot of database pages.
The readily reclaimable part of that cache is `inactive_file` in `memory.stat`, so this guard uses `memory.current - inactive_file` rather than raw `memory.current`, and deliberately not the narrower `anon` field: a WebSocket connection's steady cost is mostly kernel socket buffer memory, which `memory.current` counts but `anon` does not, so `anon` alone would undercount the exact load this guard exists to police.
Active file pages and other kernel memory the kernel does not reclaim on demand both stay counted, which is the conservative direction to be wrong in.

### Choosing the reserve

A connection costs about 144 KB, measured linearly from 100 to 1024 open sockets.
The runs that got OOM-killed died within a second of the ramp starting, meaning hundreds of connections can be admitted between one memory reading and the next before a guard that only checks "is there room for one more" would even notice - so the reserve has to cover a burst of admissions across a reading's lifetime, not just a single connection. 256 connections' worth (256 * 144 KB ~= 36 MB) plus a margin for ordinary request working memory that is not WebSocket-specific (message bodies, permission cache growth, attachment buffers) rounds up to 64 MiB.

### Caching

Reading `memory.current` and `memory.stat` on every connection attempt is correct but wasteful under a connection storm - the exact scenario this guard exists for.
Readings are cached for a few hundred milliseconds, bounding staleness to a fraction of a second while capping the read rate to a handful per second regardless of how fast connections arrive.

## One connection writes

SQLite takes one writer at a time, and it wakes nobody when that one is done.
Whoever finds the lock taken looks again after pauses that grow to 100 ms, so with several writers the disk is idle while people wait, and who goes next is chance.
So `Store` has two sets of connections, both made in `store/pool_access.rs` from the pool it is given.

- `writer` is one connection.
  Every transaction (`Store::begin_write`, `Store::turn`) and every single statement that changes something runs on it, first come first served, and a transaction keeps it until its commit.
- `pool` only reads.
  It is opened with `query_only`, so SQLite refuses a write on it at once, and `tests/it_infra/writer_queue.rs` looks for such statements in the source.

What follows from it:

- Whoever holds a transaction must not await anything that writes through the `Store`: that would stand in line behind itself.
  Judge with `Turn::store()`, which refuses every write.
- A write that is asked for often and seldom changes anything looks on `pool` first, as `Store::mark_read` does, and its statement decides again.
- A request that waited the 10 seconds of `ACQUIRE_TIMEOUT` is answered 503 "server busy, retry shortly" (`store::is_busy`).
  The write that waited changed nothing.
- The writing connection stays open for the life of the process, so the statistics SQLite plans with are refreshed by the token sweep and not by closing it.
- SQLite folds the write-ahead log into the database every thousand pages, on the connection that wrote the last of them, and waits for the disk.
  With one such connection everybody would wait along, and on a busy disk that made one writer slower than several.
  So it is switched off there, and `store/log_folding.rs` does it after a write, on a connection of its own.
  That one is closed 20 seconds after the last write: an open connection holds about 0.6 MB, most of it its own copy of the schema.
  The connections that read stay open: closing them saved 1 to 2 MB more and made an app that comes back wait 28 ms instead of 12 for its first requests (p99).
  The log starts over only once it is folded to its end, which never happens beside somebody who goes on writing, so past `WAL_SIZE_LIMIT_BYTES` the writing connection folds the rest.
- A long transaction holds up everybody who sends, as it did with SQLite's own lock, so sweeps and copies work in batches.

## Slow downloads

`crates/slimm-server/src/serve.rs`, and `STREAM_CHUNK` in `crates/slimm-server/src/http/attachment_range.rs`

A download that a peer reads slowly used to cost the server about 2.8 MB for as long as it stayed open.
About 1.9 MB of that was the kernel send buffer, which autotunes up to `net.ipv4.tcp_wmem`'s ceiling (4 MiB by default) and is charged to the container as `sock` memory, not heap.
The rest was read-ahead: hyper buffers about 400 KiB of a response ahead of the socket, and each streamed file held a 256 KiB read buffer plus the chunk being filled.
200 range readers at 100 KB/s took a 256 MiB cgroup to its ceiling in under a second: the beta deployment was SIGKILLed, and a local plain run stalled in reclaim until database waits timed out as 500s.

Each layer is now bounded to about one 64 KiB chunk ahead of the peer:

- `TCP_NOTSENT_LOWAT` of 128 KiB on every accepted socket caps the bytes the kernel queues unsent, and leaves bytes in flight alone, so a fast or long path keeps its full window.
- hyper's `max_buf_size` of 64 KiB stops it buffering more than about one chunk of a response, and also caps a request head at 64 KiB.
- `STREAM_CHUNK` of 64 KiB matches a sealed blob's chunk, so a sealed read decrypts one chunk per blocking-pool hop.

Measured on a release build in a 256 MiB cgroup, with 200 readers of a 5 MB range at 100 KB/s:

| | sock | anon above idle | peak `memory.current` |
| --- | --- | --- | --- |
| before, plain | 172 MiB | 90 MiB | 256 MiB, and 108 requests failed |
| before, sealed | - | - | OOM-killed within 0.5 s |
| after, plain | 38 MiB | 51 MiB | 123 MiB, all 200 completed |
| after, sealed | 41 MiB | 76 MiB | 177 MiB, all 200 completed |

400 sealed readers peaked at 230 MiB, so a slow reader now costs about 0.5 MB and a 256 MiB server holds roughly 400 of them; the per-member cap of 64 open downloads (`http/download_slots.rs`) bounds what one account can take.
A single whole-file read over an emulated 1 Gbit LAN (0.5 ms RTT) runs at line rate, 121 MB/s, before and after, plain or sealed, and a 40 ms, 200 Mbit path is unchanged at 17 MB/s.
A `TCP_NOTSENT_LOWAT` of 64 KiB cost about 6% on that 40 ms path, which is why it is 128 KiB.

## Uploads over slow links

`client/packages/api/lib/src/client_upload_sessions.dart`, `crates/slimm-server/src/http/attachment_uploads.rs` and `crates/slimm-server/src/http/upload_drain.rs`

A proxy in front of the server can cut a request body that takes too long: Traefik's read timeout defaults to 60 s, and Cloudflare and other people's nginx cannot be raised.
The client therefore sends a file as one plain request only when a cut would cost it a few seconds, and sends everything else in a resumable session, so a cut body carries on from what the server kept.

### One request or a session

- A file goes in one plain request when its share of the link carries it in 5 s, never fewer than 64 KiB and never more than 4 MiB.
  Until the link has been measured that is 64 KiB.
- Anything larger goes in a session when the server offers them.
  Its first part is the whole file when its share of the link carries it in 20 s, so a whole-file body that is cut anyway resumes from the server's offset instead of starting over.
  Until the link has been measured that is 1 MiB, which takes about 40 s at 25 KB/s, divided among the uploads sharing the link.
  A larger file starts with a 512 KiB probe and sizes each later part from the speed the last one measured.
- A file's share is the measured speed divided among the uploads already under way, counted from the moment each is decided on, so files picked or dropped together see each other.
  Round 3 picked four 900 KB files a few seconds apart on a 50 KB/s uplink; each went as one request sized for the whole link, took 50 to 66 s and was cut at 60 s.
- The speed comes from whole uploads and session parts, each timed to the server's answer, so bytes a socket took but has not sent never make the link look fast.
  A slower sample takes over at once and a faster one only halfway, and a measurement older than 3 minutes is dropped, since round 3's Windows uplink swung between 20 KB/s and 3 MB/s within minutes.
- A plain request that fails in a way a session could fix (a dropped connection, a timeout, a proxy's 502 or 504, the 499 Traefik answers when its own read timeout gives up, the server's 408) is sent again as a session, ahead of files already waiting for one.
  A 429 is not: the session's create would meet the same limit.
- One client holds at most three sessions at once, under the server's eight; a file waiting for one says "Waiting for other uploads…" over a still bar.
- A voice message takes the same route.
  Its create carries the voice mark, which the session echoes as `voice: true`; a server that does not echo it gets the clip as one marked request instead.
- A socket buffers far ahead of a slow link, so the percent and the solid bar are only what the server confirmed holding, and a fainter stretch past them is the part still on its way.
  Once every byte is handed over a plain request shows "Waiting for the server…" with an open-ended bar, and after a failed part the bar goes back to the offset the server holds.

### A body cut on the way

A body that stops before its declared length answers 408 with code `upload_cut`, on `POST /attachments` and on a part.
That covers a proxy cutting it, a dropped link, and a body with no byte for the 15 s body read timeout.
It was a 400 before, which the client treated as fatal, so a part cut by Traefik after a 60 s stall failed the upload instead of resuming it.

Traefik does not pass on an answer the backend sends before the request body is complete.
Behind a local Traefik v3.6.9 with default settings, a backend's early 408 to a body that stalled after 70 KB reached the client only at Traefik's 60 s read timeout, or at once when the client sent the rest, whether 1 KB or 530 KB of it was missing; straight to the backend it arrived after 2 s.
Most likely this is Go's HTTP server, which Traefik is built on: it writes no answer while its proxy's copy of the body is still blocked reading the rest.
With production's read timeout at 30 minutes, the server's 408 for a stalled part would take that long to arrive.
The client therefore fails a part itself after 20 s without a byte moving, a little past the server's own 15 s, resumes from the session's offset, and halves the next part when a proxy cut it.
It hands a body to the socket in 64 KiB pieces, so the socket's backpressure, not a copy into memory, is what the stall timer and the progress bar see.
A volume that fills while bytes are being written answers 507, the same as the free-space floor, instead of 500.

### Creating a session twice

The client mints a UUIDv7 for each session and sends it as `id` on every attempt of the create.
A create whose answer was lost and is sent again answers with the session the first attempt opened, so a congested uplink no longer leaves a second session holding one of the member's eight open-session slots for a day.
A create the client gives up on is discarded with a `DELETE`.
A session that never received a byte and has been idle for 10 minutes stops counting toward the eight, and the hourly sweep removes it, for the case where the `DELETE` arrived before the create it was meant for.

### Sessions a run leaves behind

A client that quits or crashes mid-upload cannot resume: a staged file does not outlive its run.
The client notes each session's id in its preferences before the create goes out, forgets it when the session completes or the server confirms it gone, and the next run discards whatever an earlier run left; on the web, only a tab that opens with no other tab open does.
A session that holds bytes but has gone an hour without one stops counting toward the eight, and the hourly sweep removes it, for a client that never comes back; the client gives up retrying after 10 minutes, so only a manual retry would have returned to it, and that one sends the file again.

### Two requests on one session

A `DELETE` takes effect at once, also while a part is arriving: the session's metadata goes first, and the part then answers 404 and logs at info instead of answering 500 from a write into the removed directory.
Completing a session holds it from the hash until the bytes are placed and the answer is remembered, so a second completion meanwhile answers 409, which the client retries, and then the first one's attachment; it used to hash the whole file again and answer 500.
A session whose stored bytes fail their check on completion is discarded and answers 404, so it stops holding a slot and the client sends the file again.

### Early answers turned into 502s

On slim-beta on 2026-12-05, 20 parallel `PUT`s of 250 KB to a missing session over the LAN route answered 502 for 5 of 60, and 404 or 429 for the rest.
Traefik's access log showed `OriginStatus` 502 with only 65 to 196 KB of each body forwarded.
The server answers a refusal (a 429 from the rate limiter, a 404, a 403, a 507) before it reads the body.
hyper then reads once more and closes the connection with the rest unread, the kernel answers the bytes still arriving with a reset, and Traefik, still writing the body, can see the reset before it has read the answer and reports 502.
The same runs saw 502 and one 500 through Cloudflare.
Behind a local Traefik v3.6.9, the version slim-beta runs, three rounds of the same 20 `PUT`s gave 5 to 10 answers of 502 and 2 to 6 of Traefik's own plain-text 500, so the 500 is most likely the same reset.

The server now reads an unread body to its end in the background after an early answer, so the answer is delivered and the connection stays usable.
Behind the same local Traefik, 120 of those `PUT`s then answered only 404 and 429.
It drains at most 16 MiB for at most 10 s, with at most 64 drains running, and leaves a body declared larger than that to close as before.
What remains the proxy's is turning a reset into a 502, which the client retries like any other gateway answer.

### Previews standing in

A `?w=` preview request that cannot derive or read its preview right now (an I/O error, a full disk, no memory to decode) is answered with the original and `Cache-Control: private, no-store`.
It used to carry the year-long immutable caching of a real preview, so a client kept the full original as that URL's answer.
An original that is the preview for good (a small, animated or undecodable picture) keeps the immutable caching.

## Writes outlive their caller

A closed connection and the request timeout both drop a handler wherever it is waiting.
For a write that can be between its commit and its live event, so it would be stored and nobody told.
Every request whose method is not `GET`, `HEAD`, `OPTIONS` or `TRACE` therefore runs in a task of its own (`http/finish_writes.rs`), one layer around all routes, so a route needs nothing for it.
It goes by the method alone: a `GET` that writes, such as the return from linking a Discord or Steam account, still ends with its caller.

- The work may go on for 90 seconds after its answer is given up, and is then cut off with an error in the log.
  Routes of modules get 20 minutes, because a connector's image may have to be fetched first; the container work after an install or enable is a task of its own and is not cut.
- After a cut, a change in the admin log still gets its row, which says "outcome unknown", with a minute of its own for that.
- Whoever has 8 writes going on without a caller gets a 429 for a new one; one that has begun is never cut for that.
  They are told apart as the rate limiter does: by account or webhook, otherwise by address.
  Changes in the admin log are not counted; instead a connector takes one container change and two waiting for it, and answers 409 to more.
- It takes its place under the in-flight cap before it gets its task, and keeps it until it ends.
- A body fails once the caller is gone, unless all of it had arrived.
- A stop gives open connections, this work and then the pushes under way 8 seconds together, the pushes at most one of them.
- Uploads stay outside: they can be taken up again, and what they leave behind is swept.

A handler that calls out must still have a time limit of its own for that call.
A handler that waits for a turn before it writes anything needs a limit too, and gives up when `caller_left` says so (`http/surface_lock.rs`).

## What a message sets off

`crates/slimm-server/src/message_removed.rs`, `crates/slimm-server/tests/it_modules/message_ways.rs`

Everything that follows once a message is stored or gone, for each way that can happen.
Each row is held by a test: a new way in or out gets a row here and one there.

### Ways in

| Way | Author's read marker | Module hooks | Mentions stored | `message.created` | Push | Reply count |
|---|---|---|---|---|---|---|
| Somebody or a bot sends it | yes | yes | yes, a person's retry too | yes | yes | yes |
| Poll | yes | yes | yes | yes | yes | yes |
| App or game started | yes | yes | yes | yes | yes | yes |
| Webhook | no, its account reads nothing | yes | yes, a retry too | yes | yes | yes |
| A module's post or the answer to its command | yes | yes | yes | yes | yes | yes |
| Welcome | no | no | yes, the joiner | yes | no | no, never in a thread |
| Record of a finished call | yes | no | no | yes | only a missed call | no, never in a thread |
| Typed command | no | yes | no | no, only its bot is told | no | no |
| Copied from Discord or Slack | no | no | as copied | no, clients sync | no | once, when a thread appears |

A retry of a stored message tells nobody and pushes nothing.
The read marker is announced before anything else is awaited, or it would undo a "mark as unread" made meanwhile.
Everything a client reads together with the message (name, picture, layout, mentions) is stored before `message.created` goes out.
A failure there is logged and never keeps the announcement back, because a retry would not send it either.
What the Discord-compatible API posts goes through the same routes.

### Ways out

| Way | `message.deleted` | `message.unpinned` | Forwarded copies | Reply count | Files freed | Audit entry |
|---|---|---|---|---|---|---|
| Its author | yes | yes | yes | yes | yes | no |
| A moderator, one | yes | yes | yes | yes | yes | yes |
| A moderator, several, or all of a removed member | yes, naming the batch | yes | yes | yes, once | yes | one for each author |
| Too old | yes | yes | yes | yes | yes | no |
| Message of an app nobody is in | yes | a pinned one stays | yes | yes | yes | no |
| Deleted on Discord, or its author wants the copies gone | yes | yes | yes | yes | yes | no |
| Channel deleted | no, `channel.deleted` | no | with the next retention pass | no | with the next retention pass | no |
| Copied channel taken out | no, `channel.deleted` | no | yes | of the copies | yes | no |
| Account deleted | the messages stay | | | | | |

A forwarded copy without words or files of its own goes too; one with either loses only what it forwarded and is told of as `message.edited`.
Changes go out in the order of their numbers, because a client that gets a number out of turn asks for the whole stretch again.
A big removal nobody waits for (too old) is told no faster than open clients take it in.
Copies whose original went before copies followed it are dealt with at the start, before anybody is connected, so nothing is published for them.

## Code runner broker

`crates/slimm-server/src/code_runner.rs`

The code-runner broker: this server's half of running a fenced code block through a self-hosted Piston instance (`engineer-man/piston`).

**slim-m builds no runner of its own and executes nothing itself.** This module speaks Piston's own existing `POST /api/v2/execute` and `GET /api/v2/runtimes` protocol exactly (see [`piston`]) rather than inventing a parallel one - the operator points `SLIMM_CODE_RUNNER_URL` at a Piston instance they run and trust, the same relationship this project already has with the push relay and a self-hosted LiveKit.

[`CodeRunner`] is the same first-class two-state shape `push::PushSender` models for the push relay: `SLIMM_CODE_RUNNER_URL` is optional, and absent is the default, fully supported state - a deployment that never sets it behaves exactly as it does today, with no Run affordance on any code block and nothing resembling a startup error.

**The server brokers and never executes.** Every call this file makes carries exactly the block that triggered it - a language name and the code - and nothing else: no token, no session, no way for the runner to call back into this deployment.
Whatever a compromised or misbehaving runner does, the worst it can produce is a wrong answer in the block that asked for it (see docs/decisions/0007's sharpest-edged constraint).

**Ceilings are the server's, not Piston's.** Piston already implements real sandboxing - no network access by default, an unprivileged user and Linux namespaces per submission, CPU/wall-time and memory caps, output truncation, SIGKILL on misbehaviour - and this file does not reimplement any of it.
What it adds on top: an explicit `run_timeout`/`compile_timeout` and memory ceiling on every request rather than trusting Piston's own defaults or however an operator's instance happens to be configured ([`piston::execute`]), an outer HTTP client timeout ([`CLIENT_TIMEOUT`]) so a runner that never answers at all cannot hang the request that asked for it, and a hard cap on how much of a response this server will ever read ([`piston::MAX_RESPONSE_BYTES`]), refusing rather than absorbing anything past it - the same style `http::canvas_write::MAX_PROPS_BYTES` already uses.
`Class::CodeRunner` (`crate::ratelimit::class::Class`) is the matching rate-limit ceiling, charged once per actual invocation (`http::module_commands::execute_code_runner`).

**Trusting the operator, not the code.** Running arbitrary code from whoever can type in a channel is a real risk regardless of how well Piston sandboxes it; that is why the permission bit this ships with (`Permissions::RUN_CODE`) defaults to nobody and why reaching this at all needs configuration an operator adds deliberately, never something a deployment gets by default.
An operator who enables it is trusting the people in their own space, the same trust every other write permission in this project already rests on - and it is worth saying plainly rather than dressing this up as more exotic than it is.

**Which languages** a deployment can offer is read from the runner itself ([`CodeRunner::languages`], `GET /api/v2/runtimes`) rather than kept as a list in this codebase, so a client is never offered a Run button for a language nothing has confirmed is actually installed on this specific instance - see PR #1211.

## The end of a live socket

`crates/slimm-server/src/http/ws/goodbye.rs`, `crates/slimm-server/src/serve/stopping.rs`

A connection the server ends gets a close frame: 1012 when the app may come back at once (the server stops, or the connection fell behind), 1008 otherwise.
Without one, an app behind a TLS proxy hears nothing.
Caddy answers the end of its upstream with a TLS close alert and keeps the TCP connection open, and `dart:io` does not take the alert for an end.
Measured on 2026-12-28 with Caddy 2.11: 52 seconds until an app's own unanswered pings told it, 5 ms with the frame.
A browser heard of it at once either way.

A stopping server waits for these frames, 1.5 seconds at most for all of them together.
An app that reads no more never gets its frame: its connection sits in a write until that gives up after 10 seconds, and ends with the process instead.
Without that limit one such app kept the stop waiting to its deadline, and the pushes that come after the sockets were not finished.

Everybody hears of a stop in the same instant, so the spread of the way back is the client's: `ReconnectBackoff` stretches every wait by a random share of itself.
The waits end at 16 seconds before that, so nobody is more than 32 seconds behind a server that was away for long.
With 5,000 simulated apps and a server away for 10 seconds, 26 percent come back in the busiest second; a fixed second of jitter made it 59 percent.

## WebSocket permission cache

`crates/slimm-server/src/http/ws/permission_cache.rs`

One connection's memory of which channels its viewer may see.

`authorize` asks `has_permission` once per delivered event, and that resolves to five queries (channel, two role queries, overwrites, timeout deny), six on a typing frame.
`MAX_CONNECTIONS` is 1024 against a read pool of 8 shared with the write path, so a busy channel spends most of the pool re-deriving an answer that changes far more rarely than messages arrive.

A whole [`Permissions`] set is cached rather than one bit.
`authorize` no longer asks one question: a frame can need a second bit beyond `VIEW_CHANNEL` (a live transcript line needs `VIEW_TRANSCRIPTS`), matching what its read route requires, so a member denied that bit by an overwrite is not handed over the socket what the route refuses them.
A canvas frame needs only `VIEW_CHANNEL`, since a member without `USE_CANVAS` spectates the canvas.
Caching the set costs nothing over caching the bit - `has_permission` is `permissions_in_channel().contains`, the same five queries - and an earlier version of this doc argued the opposite from a mechanism that is gone: what made a set risky was event-keyed invalidation, and the epoch below replaced that.
A set taken at epoch N is exactly as fresh as one bit taken at epoch N.

**The dangerous direction is one-way.** A stale `true` delivers an event to somebody whose view was just revoked; a stale `false` merely withholds one they will get on reconnect.
Two things bound it:

- **[`Hub::permissions_epoch`], which is what makes this correct.** An entry is only reused while the epoch it was taken at still stands, and the hub bumps that inside `publish`, before the send. So a revocation invalidates every connection's entries the moment the publishing request reaches its publish call, with no dependence on when - or in what order - any connection receives the event.

Keying on the events themselves was tried first and is wrong, which is worth recording because it looks right.
Delivery order across concurrent writers is best-effort (`hub.rs`'s own module doc says so), so a connection can be handed a `message.created` from one request before the `overwrite.changed` from another that had already committed.
Invalidating as each event arrives leaves the pre-revocation answer serving that message, and every other one that wins the same race.

- **[`TTL`], as the outer backstop.** The epoch only moves for events that are published; it says nothing about a route that writes permissions and publishes nothing, which is the failure this codebase actually had - the 2026-07-30 audit found `roles.rs`, `overwrites.rs` and `channels.rs` publishing nothing at all, and invite redemption still grants a role with no event. Expiry turns "a permanent leak" into "at most [`TTL`] of one".

The residual is the gap between a handler's commit and its `publish` call.
A handler can still await between the two, so every write runs to its end (`http/finish_writes.rs`) and a dropped request still publishes, and a role or bot permission update reads what it announces inside its own write.

An error is deliberately never cached: a transient read failure fails closed for its own event and leaves nothing behind, so one blip cannot silence a channel for the rest of the window.

## Unique canvas op timestamps

`crates/slimm-server/src/store/canvas/canvas_op_clock.rs`

A per-op timestamp, unlike plain `now_ms()`, guaranteed never to repeat for as long as this `Store` exists.

`canvas_objects.deleted_at` doubles as the fence `restore_candidates`'s `clear` branch matches a whole batch of un-delete candidates against (`WHERE deleted_at = target.created_at`), on the stated assumption that "the single writer this database has means no other write can share that millisecond." That conflates strict ordering with distinct values: two sequential `submit_canvas_op` calls can read the same wall-clock millisecond from `SystemTime::now()`, which is well within reach on a fast SQLite/WAL commit.
A `remove` and an unrelated `clear` sharing one timestamp would let restoring the `clear` silently un-delete whatever the `remove` touched too - even a member's own removal of their own object, with no `MANAGE_CANVAS` involved in that removal at all.

Every canvas-op write already runs inside `Store::begin_write`'s exclusive `BEGIN IMMEDIATE` lock, so calls into this function are already totally ordered within one process's lifetime; the in-memory counter alone only has to break a tie between two reads of the same millisecond, not coordinate concurrency none of these calls can have.

A bare in-memory counter resets to zero on every process restart, though, and a burst of concurrent submissions just before a crash can have pushed it several milliseconds ahead of the wall clock; if the process restarts fast enough for real time to still be inside that window, the first post-restart call could return a value a still-live, un-restored fence already depends on being unique.
Seeding the counter from `MAX(created_at)` already committed to `canvas_ops`, once per `Store` (so once per process, since a restart constructs a fresh `Store` rather than reusing one that outlived it), closes that: the seed is read inside the caller's own write-locked transaction, so no call on this `Store` can race ahead of it, and the database itself cannot move backward across a restart the way an in-memory counter does.
This does not, and cannot, protect two separate processes writing the same database file at once - each would seed and then advance its own counter independently - but nothing in this project's single-process architecture is meant to allow that in the first place.

The seed query names every kind explicitly rather than a bare `SELECT MAX(created_at)`: over a `canvas_ops` growing without bound (`move`/`reorder` rows are never swept, see `canvas_ops_sweep.rs`'s own module doc), an unfiltered `MAX` cannot use an index at all and pays for a full table scan under this same write lock.
Matching the `canvas_op_kind` CHECK constraint's own list against the `canvas_ops_kind_created_at` index turns that into one index descent per kind - a handful of steps regardless of table size, the same optimization that also makes the sweep's own per-kind queries cheap.

## Voice routes

`crates/slimm-server/src/http/voice.rs`

Joining a channel's voice room, and seeing who else already has.

Most of these routes are almost entirely the check in front: the token this hands back is a bearer credential the SFU trusts, so what a caller may do in a room is decided here, once, from their permissions in that channel.

Eviction is the other half of that.
A minted token cannot be revoked, and the SFU renews the token of everyone it accepts, so removing someone from the room is what makes a kick take effect, and a join with no token minted in the last 120 s is checked again when its webhook arrives (a locked room, a module's join hook, a removed member).
Speak and Use Canvas are grants fixed at mint, so a change while someone is in the call is pushed to the SFU with `UpdateParticipant` rather than waiting for a rejoin.

The roster is read-only: `VIEW_CHANNEL` is the gate, the same bit that lets a member read a text channel's messages without also being able to send into it.
A participant who chose to appear offline is dropped from every viewer's roster but their own, the same treatment [`crate::presence`] gives every other surface; see [`roster`]'s doc comment for why that is a deliberate call rather than an oversight.

The heartbeat pair is the exception to "the check in front": `heartbeat` is gated the same way minting a token is (a first one also meets the lock and join hook unless a token was just minted or the SFU already lists the member), but `forget_heartbeat` is not gated at all beyond authentication, because forgetting a caller's own liveness marker exposes nothing about the channel it names.

The heartbeat pair is also where [`Event::VoiceActivityChanged`] is published: on the first heartbeat for a `(user, channel)` pair (a join) and on a real forget (a clean hangup), each a single lock-held check-and-write against [`crate::voice::VoiceService::record_heartbeat_reporting_new`] / [`crate::voice::VoiceService::forget_heartbeat_reporting_removed`] so a routine refresh never republishes and two concurrent first heartbeats cannot both publish either.
The third publish site, the stale-heartbeat sweep, lives in `lib.rs` rather than here.
The mute and deafen reports (`voice_self_state.rs`) publish it too, for a caller with a call on record, so a roster read from outside the call shows who is muted; the SFU carries the mute itself, on the caller's own track, and `is_muted` in the roster is read from there.
The first heartbeat and both reports drop the cached roster before they publish, so the re-read they prompt is never answered from before them; a report from a caller with no call on record still drops it, and tells nobody.
A microphone track's `track_published` or `track_unpublished` webhook publishes it as well, since that flips `is_muted` with no mute report.
A mute report waits up to 2 s for the SFU to show the reported state before it publishes, because the mute travels the signal websocket and can land after the report.
The sweep asks the SFU before it evicts: a member whose heartbeat went stale is kept while LiveKit still reports them `ACTIVE`, up to three times the stale threshold, because heartbeats travel the API path and that can break while the call's media is fine.

## Voice heartbeat and answering a ring

`crates/slimm-server/src/http/voice.rs`

Refreshes proof that the caller is still on this channel's call.

`CONNECT` is the gate, the same one minting a token requires: a heartbeat for a room the caller could not have joined is not evidence of anything.
Best-effort by design on the client, and idempotent here - repeating it only pushes the deadline out further.
See [`crate::voice::VoiceService`] for what a heartbeat that stops arriving eventually causes.

Publishes [`Event::VoiceActivityChanged`] only on a first heartbeat for this `(user, channel)` pair - a real join - never on the routine refreshes that follow it every few seconds for as long as the call lasts.

A FIRST join is also what answers an outstanding [`crate::voice::CallRings`] ring naming this caller as the callee, since nothing separate marks answering: joining a call *is* answering it.
A later keepalive from someone already in the room answers nothing.
See `voice::ring`'s own module doc for why answering has no route of its own.

The ring is claimed BEFORE the heartbeat is recorded, and the ordering is load-bearing rather than incidental.
`CallRings` and `CallHeartbeats` are separately locked, so with the record first there was a window - a few milliseconds against a 30-second timeout - in which [`crate::sweep_stale_call_rings_at`] could take the ring between the two.
The callee ended up genuinely joined while the server published `TimedOut` and evicted the CALLER, leaving one person alone in a room with no `Answered` event ever sent.
Claiming first makes the two outcomes exclusive: either this takes the ring and the sweep finds nothing, or the sweep took it first and this reads as an ordinary join, which is exactly what it is by then.

[`crate::voice::VoiceService::has_heartbeat`] gates that claim, and it is not redundant with the ordering above.
Moving the claim ahead of the record also moved it out from behind `is_a_real_join`, so without this gate EVERY heartbeat would try to answer - including the routine 15-second keepalives a call sends for as long as it lasts.
A caller hanging up and immediately calling back, while the callee is still sitting in the room, would then have that second ring answered by the callee's own background timer within 15 seconds, with the callee never seeing or touching it - and an explicit Decline would be racing their own keepalive to the lock.

The read-then-write that gate opens is the one [`crate::voice::VoiceService::has_heartbeat`]'s own doc warns about, but it is harmless here: it decides only whether to ATTEMPT the claim, and `CallRings::answer` is itself atomic, so two concurrent first heartbeats can both attempt and exactly one can win.
The publish that genuinely needs the single lock-held check still uses `record_heartbeat_reporting_new`, untouched.

## Module host and ABI v1

`crates/slimm-server/src/module_runtime/mod.rs`

The module host: runs an installed module's wasm artifact under strict resource limits, per docs/decisions/0021-modules-and-the-dock.md's Phase 3.
This is the one place in slim that executes module code; everything above it (`http::module_commands`) only decides *whether* a call may reach here, never what a module does once it has.

## Module ABI v1

A module is a wasm binary that exports exactly two functions and one memory, and imports nothing at all - see [`ModuleHost::run`] for why a single import of any kind is refused outright rather than sandboxed.

- `memory` (exported linear memory). - `alloc(len: i32) -> i32`: reserves `len` bytes inside the module's own memory and returns a pointer to them. Called once by the host, before `run`, to get somewhere to write the request. - `run(in_ptr: i32, in_len: i32) -> i64`: given the request the host just wrote at `in_ptr`/`in_len`, returns a packed `(out_ptr << 32) | out_len` pointing at the response, written wherever the module likes (its own static data, a second `alloc`, or the input region reused in place).

The host writes a UTF-8 JSON request into the memory `alloc` returned, calls `run`, and reads `out_len` bytes at `out_ptr` back as a UTF-8 JSON response.
What that JSON looks like is a contract between `http::module_commands` and the module, not this host: see that module's own doc for the `{command, input}` / `{ok, output}` / `{ok: false, error}` shapes.
[`ModuleHost::run`] itself only moves bytes; it has no opinion about what is inside them.

No imports means a module can only compute: it cannot touch the network, the filesystem, or anything else in the host process.
That is the entire v1 security model, and it is why every other capability a module might eventually want (posting a message, reading a key-value store) has to come later as an explicit, mediated host function rather than ambient access - see decision 0021's "no ambient authority" principle.

## The mediated-capability surface (decision 0023)

[`ModuleHost::run_with_capabilities`] is the seam for that "later": with a [`CapabilitySurface`] enabled, a module may import the single gated `slim.host_call` function (and nothing else), whose requests the surface gates and answers: the gate ([`capabilities`]), [`kv`]'s `kv.store` and [`post`]'s `message.post`.
A run is enabled only for a module an admin approved a host capability for; every other run passes [`CapabilitySurface::Disabled`] and behaves exactly as the import-free model above.
See [`capabilities`] for the gate and the fail-closed guarantees.

## Sleeping between visits

`crates/slimm-server/src/sleep.rs`

A server that is used an hour a day can be started when somebody comes and end when nobody needs it.
Starting it is the work of another program on the same machine, called the supervisor here; this is what the server does for it.
Nothing of it happens unless `SLIMM_CONTROL_SOCKET` or `SLIMM_CONTROL_FD` is set.

### The control socket

A Unix socket with mode 0600, one JSON object a line, one supervisor at a time.
It is no part of the HTTP surface, so nothing outside the machine can reach it.
The server makes it at the path in `SLIMM_CONTROL_SOCKET`, or the supervisor makes it and hands it down as the open file `SLIMM_CONTROL_FD`; then it decides who may reach it.
The first answer means that the server is ready, so a question can be asked right after the start and waits.

| Question | Answer |
| --- | --- |
| `{"ask":"status"}` | `version`, `connections`, `parkable`, `quiet_since`, `awake_because`, `next_due_at` |
| `{"ask":"sleep"}` | `{"sleep":false,"because":[...],"next_due_at":...,"ask_again_at":...}`, or `{"sleep":true,"next_due_at":...}` |
| `{"ask":"sleep","quiet_ms":3000}` | the same, after another quiet time than the server's own five seconds |
| `{"ask":"sleep","park":true}` | the same, and app sockets that a front door goes on holding do not count, see below |
| `{"ask":"attached"}` | that of `status`; the front door has brought back every socket it still had, so nothing waits for more |

Times are Unix milliseconds.
`next_due_at` is null when nothing is due, and in the past when something is overdue.
After `"sleep":true` the server is gone in a moment, with exit code 0 and its database closed.
The same `next_due_at` is in `asleep.json` beside the database, on disk before the answer.
It also has `version_answer`, the body of `/version` as this server would go on giving it, for whoever answers in its place; null when it could not be made.
The file stays under 10 KiB however many people there are; whose app sockets are parked is in `asleep-sockets.json`.
A process that is gone without that file has crashed and has to be started again at once.

The supervisor starts the server at `next_due_at` or when somebody connects, whichever is first.
To notice the second it makes the listening socket itself and hands it down with `SLIMM_LISTEN_FD`: while no server runs, whoever connects waits in that socket.
Without the handed-down socket, somebody who connects while the server ends is refused.
Asking `/healthz` over and over keeps a server awake, since each of those is a connection; `status` does not.

### What keeps it awake

- An open connection, and five seconds after the last one of somebody, so that a visit is not cut into pieces.
  A supervisor may ask for another quiet time with `quiet_ms`.
- Work that would be lost: pushes on their way, exports, copies from Discord, clean-ups after a deletion.
  It is counted from its start by `sleep::work::spawn`, and `bare_spawn_gate.rs` lists every task that is not and why it may be cut.
- What only memory knows for a while: calls and rings, an encrypted call also before its apps have shown up again after a restart, a token for a call that was just given out, commands a bot was given and may not have, events a module has not had yet, the message of a web app nobody plays any more.
  Each says itself for how long, with `sleep::work::keep_for`: a new thing in memory that must not be forgotten needs that, or a place in the file below.
- A copy from Discord that says it is running, so also between two tries to reach Discord.
- A running sync with Discord. With a bot of its own always, because nobody would wake the server for a message there.
  With the bot of the host only while something is being read, applied or sent, and at most two minutes for a gap; before it ends it tells the gate how far it came (`Links::fall_asleep`).
- Something due within 15 seconds.

Rooms that modules keep in a text channel, private answers of bots with their buttons, files given to a bot in a form, the ids of finished uploads, used-up rate limits and whom a voice notice has just reached live for seconds to a day.
Waiting for them would cost more than writing them down, so they go into `asleep-memory` beside the database, sealed with the data key, and are read again at the start.
A restart still ends them (decisions 0037 and 0131).

### The order of the steps

1. If a connection or a counted task is there, the answer is no.
2. No sweep begins any more; one that runs gets two seconds to end.
3. Everything above is asked again, with the database this time.
4. The write-ahead log is emptied while the server still listens, since that can take a while.
   Then everything is asked once more.
5. The accept loop looks whether somebody waits in the listener.
   If so it serves them and the answer is no.
   If not, and still nothing is counted, it drops the listener, and from here on nobody reaches this process.
6. The sockets the front door keeps get their last frame and close.
   Then the database is closed, the note is written, the answer is given and the process ends.

A kill before step 6 leaves no note, and the next start finds the database as after any crash.
A kill after it leaves a note that is true.

The control socket is opened last at the start, so whoever can connect to it finds a server that answers requests too.

### Sockets the front door keeps

An open app is an open socket, so by itself it would keep its server awake all day.
A front door between app and server can hold the app's end while the server sleeps, and the app notices nothing.
Its frames are never sent to an app, so they are not in the schema.

- The door marks every connection it opens with the header `x-slimm-door`.
  It counts only on a listener that was handed down, and there only from a Unix socket or from the machine itself; everywhere else it is ignored.
  A TCP port on the loopback address can also be reached by other programs of the machine, so a Unix socket is the better one.
- Where the door may come in, a connection begins the five seconds anew only if somebody this server knows used it: a token was right, or a session began.
  Such an answer has the header `x-slimm-known: 1`, which the door takes off.
  On `/ws` the first text frame says it, since a ticket comes only after the upgrade: `{"type":"hello","protocol":1,"moderation_seq":0}` or, to a door that resumes, `{"type":"resumed","published":0}`.
  Any other first frame, or a close, means not accepted.
- On a request that a device or a program sends by itself the door sets `x-slimm-background`, and then it does not count either, or the report a phone sends every 45 seconds would keep a server awake for good.
  It is believed on the same listeners as `x-slimm-door`.
- Asked to sleep with `"park":true`, the server sends on each of these sockets everything that was published so far, then `{"type":"park","state":"..."}`, and closes it.
  The order to park waits its turn behind the events in the same queue, so a socket has sent every event before it.
  The state is sealed with the data key and names the session, what others were last told about the person, what the app had declared, and how many events had been sent when the order was given.
- The next server gets `{"type":"resume","state":"..."}` as the first frame of a new connection, from the door itself and so without `X-Forwarded-For`.
  With `"last_ping"`, the time the app last said that it is there, the server goes on counting its silence from then.
  It checks the session, tells nobody that somebody came, writes nothing, and answers `{"type":"resumed","published":0}`.
  The number counts the events since the start: with anything but 0 the socket may have missed one, and the door closes the app's end so that the app catches up as after a broken line.
  `published` in the note is the number of events at the very end, read after the database is closed.
  Where it differs from the number in the state, or is missing, the server adds 1, so an event between the order and the end is never a silent gap.
- A state is good for the very next server only.
  The note names the sleep, and `SLIMM_SPACE_RUN` has to be one higher than before if the supervisor counts its starts.
  After a crash in between, a second sleep or a session that ended, the answer is `{"type":"error","message":"resync"}`.
- Until a socket is back its owner still counts as here, and the sweeps wait.
  That ends with the last socket, with `attached`, or after three seconds, and then whoever is missing is told as gone.
- `next_due_at` includes the moment the first of these people turns idle, since the others are told.

### What is due

`store/next_due.rs` asks for each promise with a time what its sweep asks for: polls, module timers and schedules, scenes that redraw themselves, archives, the retention of messages, calls, transcripts, logs and screen pictures, idle trial accounts, marks of where accounts sign in from and accounts that waited too long to be let in, a copy from Discord that nobody goes on with, and a deletion that was cut short.
A push the relay has yet to take is due at its next try, so a sleeping server is started in time to send it.
A new sweep that keeps such a promise belongs there too.
While the Space is read only, only what deletes by a promised date and the end of an export are due, because nothing else runs.
Clearing what nobody is promised, such as expired tokens or files on no message, waits for the next visit.

After a sleep the sweeps do not wait half a minute before an overdue pass, as they do after a crash.
A poll's end is told once, and a module timer or schedule is claimed before it runs, so a kill in the middle of that run loses it and never repeats it.

## Moving a Space

A hosted Space leaves with everything, and one from somebody's own machine comes in (`src/moving/`).
Both happen inside the server of that Space, so nothing outside of its walls ever opens a database.
`SLIMM_MOVE_PACK` starts either way: `out:` or `in:` and the SHA-256, in hex, of a word that every request below has to carry as its bearer token.
It is meant for whoever hosts the Space, so these routes are not in `schema/openapi.yaml` and do not exist without the setting.

Out: `POST /move/out` takes a list of `{name, text}` to put beside the data, and packs in the background while the server is read only.
`GET /move/out` says `none`, `making`, `ready` with `bytes`, `sha256` and `left_out`, or `failed`.
`GET /move/out/pack` gives the file and goes on after a broken connection (`Range` with `If-Range`).
The file is a plain tar: `slimm-pack.json` first, the database, the uploads as they lie on the disk, the module databases, and `SHA256SUMS` last.
An encrypted Space stays encrypted in it, and its data key is not in it.
A module database that is damaged is left out and named in `left_out`.

In: `POST /move/in` announces `{pack, bytes, version, database_bytes}`, `PUT /move/in/data?at=N` adds a piece and answers with the place to go on from, and `POST /move/in/finish` takes the data key.
Until the Space is in, every other route answers 503 with the code `moving_in`.
What arrives is hostile until shown otherwise:

- Only regular files under names of a fixed shape are taken from the tar, and never more bytes than were announced.
- No database that arrives becomes ours. It is opened with `trusted_schema` off, checked, and only values of tables and columns that our own migrations made are copied into a new database. Triggers, views and tables of its own stay behind.
  Before the later migrations run in it, its triggers and views are replaced by those of our migrations up to its version.
- That copy is made once as a rehearsal. Only when it worked and nobody else uses the Space here (or `may_replace` allows it) does the same copy go into the real database.
- Uploads are checked against `SHA256SUMS`, and a database has to unlock with the key that was sent.

A stop at any point goes on at the next start, from the bytes that are there or from the note that says which copy was running.
A start without the setting finds that note too: it ends the copy first and then stops, so that the next start reads all of the Space.
The hosted side then encrypts everything anew with the key of the new Space.

With a second place every commit waits for the other host, so many small files would wait thousands of times.
Uploads that came plain are therefore sealed before the copy, with their rows in the rehearsed database, and `second_files` gets the rows of many files in one commit (`SecondFiles::send_all`).
A file counts as sent only once the store has it, and what a stop leaves unwritten is sent again.

## Metrics endpoint

`crates/slimm-server/src/http/metrics.rs`

`GET /metrics`: process resident memory, request counts by rate-limit class, per-route request latency, SQLite pool occupancy, currently open WebSocket connections, the memory-admission guard's own view of its ceiling, usage and refusals (`crate::hub::memory_guard`), and whether the configured SFU answers - as Prometheus text exposition format.

Built to close the exact gap CLAUDE.md records: LiveKit crashlooped for half an hour behind a `voice enabled` line that only ever reports the server's own config, never whether the SFU it names actually answers.
`compose-smoke` now checks that by hand once, at deploy time; this makes it an ongoing, scrapable signal.

**Per-route latency** is recorded continuously by [`super::route_timing`], not sampled lazily the way `store/analytics.rs`'s memory time series is: a latency reading taken only when an admin happens to open a screen would answer for whatever request happened to be running at that moment, not for the traffic in between - useless for finding a slow route.
See that module's own doc for the cardinality reasoning behind labelling by route template rather than raw path.

**Auth**: gated on an authenticated session holding `MANAGE_SERVER`, the same bit `/space/analytics` already gates on, rather than left open the way `/version` is.
`/version` discloses a handful of deployment-wide facts an unauthenticated caller needs before an account exists; this discloses traffic volume by class and connection counts, which is a member-count-adjacent signal about a specific self-hosted community, not the kind of thing this project leaves unauthenticated.
There is no service-account or API-key concept in this server, so an admin's own session token is what a Prometheus scrape has to carry; a dedicated scrape credential is a reasonable follow-up if that friction turns out to matter, not built here.

**Rate limit**: `Class::Write`, not the generous `Class::AuthedRead` most authenticated GETs use, because `write_voice` below makes a real, uncached outbound call to the configured SFU on every scrape - a cheap list read this is not, and a scrape interval short enough to blow `Write`'s budget is already misconfigured against the SFU it is probing.

**No metrics crate.** `docs/dependencies.md` already declines a charting package for three bar charts on the grounds that a small, bespoke output is a function, not a dependency; four gauges and two counter families hand-rolled as text is smaller still, and a crate like `prometheus` or `metrics` would bring its own registry, encoder, and (for `metrics`) an exporter trait object this server has no other use for.

## Message search

`crates/slimm-server/src/http/search.rs`

Full-text search over messages, backed by the FTS5 index kept current by the triggers in migration 0002, plus an operator layer over it: `from:`, `in:`, `has:`, `mentions:`, `pinned:` and the dates.
The grammar users type is [search.md](search.md); the predicates are `store/messages/message_search_filters.rs`, each probing a table by its message key, so none needs an index of its own.

Two routes share every bit of this file beyond their own permission scoping: `GET /channels/{channelId}/messages/search` (a conversation's search, an `in:` chip picked from a list) searches one channel, named in the path or by `in:`, and requires `VIEW_CHANNEL` on the path channel up front; `GET /search/messages` (the palette's search with no picked `in:`) has no path channel to check and instead searches every channel [`crate::store::Store::visible_channels`] says the caller can view, or the subset of those named by `in:` when given.
Neither ever reaches a channel the caller cannot view: [`resolve_scope`] is the one place `in:` is resolved and permission-filtered for both, and the cross-channel route's default scope is `visible_channels` itself, which only ever returns channels `VIEW_CHANNEL` already grants.
`visible_channels` also excludes DMs and threads (see its own doc comment), so cross-channel search never reaches a DM the caller was not searching directly.

Plain words in `q` match as prefixes (`Win` finds `Windows` and `Win11_24H2.iso`): the tokenizer indexes that file name as `win11`, `24h2` and so on, and a typed `Win` is none of those whole.
A word of one character matches whole tokens only: there is no `prefix=` index, so `"w"*` would walk every term starting with `w` across all channels (0.06-0.18 s measured per letter, more on a large deployment).
A `q` that uses FTS5's mini query language (`AND`/`OR`/`NOT`, `"phrase"`, `NEAR(...)`, an explicit `*`) reaches FTS5 as written, and `uses_fts_syntax` is what tells the two apart.
That is safe against leaking another channel: the index has exactly one column (`content`), so a query string has no other column to pivot to, and the channel restriction is an ordinary SQL predicate the query text can never reach, never part of the `MATCH` expression itself.
See [`crate::store::Store::search_messages`] for the rest of that reasoning and for how a malformed query surfaces as [`SearchError::InvalidQuery`] rather than a 500: SQLite only validates FTS5 syntax once the statement runs.

The operators are parsed client-side (`message_search_query.dart`, folded into parameters by `message_search_request.dart`), which is why this file only ever sees them as already-split query parameters - `q` never carries `from:nick` as literal text a caller could exploit to widen a channel restriction the way `q` itself cannot.

Channel and member search need no route here at all: both are already answered from data the client already holds permission-correctly.
`GET /channels` only ever lists what [`crate::store::Store::visible_channels`] grants, so the client's local channel list is never wider than that; the member list (`GET /members`) is deployment-wide by design (see `http::users`'s own doc comment), not scoped to a channel, so there is no per-channel visibility question to get wrong there.
The command palette (`command_palette_items.dart`) filters both lists by name locally.

## Where secrets are stored on each platform

`client/packages/platform/lib/src/persistent_key_store.dart`

Persistent [KeyStore] backends.

iOS, Android, macOS and Windows all get the platform keychain (Keychain, Keystore, Keychain Services, and DPAPI-backed Credential Locker in turn) through flutter_secure_storage: none of those four backends depends on a background service that might not be running, so the OS itself guarantees one is always present, on a laptop exactly as on a phone.

Linux keeps the session pair, the account index and the database key in `slimm_secrets.json` (`FileKeyStore`), a 0600 file in a 0700 directory, whether or not a keyring is running.
The client never asks the Secret Service, and the bundle links no libsecret: a fresh install, a window manager with no keyring agent and a container all run none.
The file is weaker than a keyring: no OS-enforced encryption at rest, and it does not resist another process running as the same OS account, but it is not readable by a different account on a shared machine.
Whether to add a keyring backend is an open question for the owner (`docs/OPEN-QUESTIONS.md`).

On iOS the session pair, the account index and the database key are `first_unlock_this_device`, not `WhenUnlocked`.
A call keeps the app running with the screen locked, a token rotation in it must be saved, and a locked-phone write to a `WhenUnlocked` item is refused and drops the saved sign-in.
The class is still `ThisDeviceOnly`, so nothing rides into iCloud or a backup.
`MigratingKeyStore` moves an item an earlier build wrote as `WhenUnlocked` the first time it is touched: the keychain keeps one item per account whatever its accessibility, so the old item is deleted and the new one written, and a failed write puts the old one back.

macOS and Windows used to sit on that same file, back when this reasoning was written for "desktop" as a whole rather than for Linux specifically.
Both ship a real OS-backed keychain with the same always-present guarantee as the phone platforms, so there is no longer a reason to leave them on the weaker fallback; [migrateLegacyFileSecretsIfNeeded] is the one-time move for an install that already has secrets sitting in that file from before this change.

The web build still uses flutter_secure_storage for the local database key and the account list, but not for the session: values there are AES-GCM encrypted under a key that itself lives in `localStorage`, so that is obfuscation against a casual look, not secrecy against script running on the same origin.
The web client's refresh token therefore never reaches it.
The server sets the token as an HttpOnly, Secure, SameSite=Strict `__Host-` cookie, the access token stays in memory, and storage holds only the public account id (decision 0141).
One script injection on the origin can then use the 15-minute access token the tab holds, but cannot read the 30-day refresh token.
A plain-http LAN address or a server on another origin cannot use the cookie, so there a tab keeps nothing and a reload signs in again.

## Voice call generations

`VoiceController` bumps a call generation on every join and every leave, and each async step records the generation it started under.
A channel switch or a hang-up mid-join starts or ends a newer call on the same instance, so every write after an await first checks it is still current.
Without the check an abandoned join's belated failure landed as the current, different channel's error and hid a call that had actually connected (`voice_controller_join_race_test.dart`).

Leave is guarded the same way.
Tearing a session down is a round trip to the SFU and nothing in the UI waits on it, so someone who hangs up and taps a channel again straight away can have a newer call connected by the time the old leave resumes.
Everything after that point belongs to the newer call, so a superseded leave writes nothing: not the state reset, which left a live call with no channel id, and not the heartbeat forget, which the server turns into a hangup it broadcasts to everyone else.
The heartbeat entry the abandoned call leaves behind is what the server's staleness sweep (`voice/heartbeat.rs`) exists to collect.

The controller composes small collaborators for the rest of its surface: input settings, audio devices, participant volumes, camera hiding, video controls, screen share, rejoin, the SFU connect and the session-state sync.
Each takes a `VoiceStateAccess` rather than the controller, and the controller exposes them as `input`, `devices`, `volumes`, `cameras`, `video` and `share`.

## What a call that comes back keeps

A join into the channel the call is already in is the same call coming back: the automatic rejoin after a drop, "Try again", a re-click.
It keeps the microphone as the person left it, and so does a moderator's move, so neither opens a microphone that "Join muted" or a mute closed.
The preference from before a muted join returns only when the call is left or the person switches channel themselves (`voice_rejoin_keeps_mute_test.dart`).

Deafen is kept by the session whenever a join replaces a call that was never left, and cleared by a leave.
The app tells the server again once the new connection is up, because the deafened mark lives on the participant.

A mute or unmute asked before the SFU has answered a join has no publication to act on.
The session remembers it, and the join opens the microphone accordingly instead of with what it was started with.
A mute also stops a capture that was opened ahead, see below.

## How a join gets the microphone out

A join asks for its token, connects to the SFU and publishes the microphone, and three things run beside those steps instead of after them (`VoiceJoinMic`, `MicPreOpen`).

- The look for unplugged devices starts with the token request (`VoiceSession.prepareJoin`), and is left out when no device was chosen.
- The capture opens when the connect starts, which is after the tap and after the token said the person may speak.
- The publish goes out when the SFU has answered (livekit's `RoomConnectedEvent`), not when `Room.connect` returns, which waits for the receiving connection and lands behind the drawing of the call screen.

A capture opened ahead is in no connection, so nothing is sent from it before the publish.
It is stopped by a mute, a hang-up, a lost Speak right, a newer join or a connect that fails, and a publish under way is silenced or stopped the same way.
A muted or listen-only join opens nothing, not even to list devices on Windows (`mic_pre_open_test.dart`, `join_device_check_test.dart`).

Phones and Macs keep the old order.
livekit starts the recording device itself there and only a stop call ends it, so a dropped capture could leave the system's microphone light on.
On Linux and Windows the sound device itself opens only with the first sent sound, whatever the track does, so opening ahead saves the most in a browser.

A hang-up waits `kLeaveGoodbyeWait` (2 s) for the SFU to acknowledge the leave, then disposes the room whatever it heard.

## Call lifecycle across devices, restarts and stalls

What the 2026-11-19 call audit found by driving two browsers against a real server and SFU, and the rules that came out of it.

A member is on one call.
Within one room the SFU enforces that itself: a second connection with the same identity ends the first.
Across rooms nothing did, so "Join here", which says the call moves to this device, left the first device in its own channel with an open microphone.
The join webhook now ends the member's call in every other room (`http/voice/voice_one_call.rs`), but only a connection the SFU lists as older than the join, so a join reported late cannot end the call the member has since gone back to.
Bots are exempt, because a program may serve several calls at once.

Which call wins is decided by what the member asked for, not by which connection is newest.
A device that lost its network comes back on its own, and its join is then the newest one: left alone it would end the call its person has since picked up on another device, while the first device sits in a pocket.
It comes back two ways, and each has its own guard.
The SDK reconnects by itself on a token the SFU renewed, without asking this server, so the server remembers the room each member last asked a token for (`voice/asked_calls.rs`) and only a join into that room ends other calls; a join into any other room is itself removed.
After the SDK gives up, `VoiceAutoRejoin` asks for a new token, so that request carries `automatic=true` and the server refuses it with `code: on_call_elsewhere` when the account is on a call in another channel, or in this one on another device.
The client then stops trying and says so; "Try again" is a person's own join, which is never refused this way and moves the call back.
The record of who asked for what is in memory, so after a restart a join with no token on record ends nothing and the member can be on two calls until either hangs up, which is what every join did before this rule.
An older server ignores `automatic`, and an older client never sends it; the webhook rule covers the SDK's reconnect either way.
The device that loses its call is told why: after the SFU accepts the removal the server sends that account a `voice.removed` frame with `reason: other_device`, and the client says "Your call moved to another device." instead of "You're no longer in this call."
The frame and the SFU's drop race, so the client takes either order: a frame first marks the call, and the drop that follows reads as moved; a drop first is shown as a removal until the frame replaces its text and cancels any comeback queued for it.
Within one room the SFU's own duplicate-identity drop already names the other device once the roster confirms it.
After the other device hangs up, the first can still be offered "Join here" for a call nobody is in, until its next roster read of that channel drops the sighting (`voiceSelfSeenTtl` bounds it at 90 s).

The SFU's "duplicate identity" does not mean another device.
A client whose signalling stalls reconnects with the same identity while the SFU still holds the old connection, and the SFU ends one of the two as a duplicate.
When it ends the one the client is listening on, the client is told it joined from another device, which used to end the call for good.
Freezing the SFU for 25 s (`docker pause`) did this to both people of a two-person call, and the room kept a silent connection for each of them for another 37 s.
Only the room can tell the two cases apart, so that drop is queued for a rejoin like a lost connection and the attempt first reads the roster: `this_device` false for this account means another device holds the call, and it stays there (`voice_rejoin.dart`).
A roster that cannot be read (an SFU the server cannot reach, a rate limit, a network that is still coming back) says neither, so the blame stays and the next attempt asks again instead of joining.
Reading a failed request as "not listed" was the larger way a blamed drop took a call back from the device its person had just moved to, larger than the stale listing below, because a failing network is exactly when a drop is blamed.
When the attempts run out with the room never read, the call stays ended with "Try again".
The roster is cached for 2 s and the first attempt waits 2 s, so a listing from before the other device's join is unlikely but not impossible.
The rejoin that follows is marked `automatic`, and the server checks the room again, uncached, before it hands out the token, so a stale listing no longer costs the other device its call on a server that knows the parameter.

A heartbeat is keyed by member and channel, not by device.
A device that lost its call to another device must therefore not send the forget when its person dismisses the ended call, or it ends the other device's place on record until that device's next beat.
That holds from the moment the SFU blames another device, before the roster has answered, and after a refused automatic rejoin: until something says the call is this device's again, its place on record is not this device's to end.
The heartbeat lets go of the call at that same moment, because a hang-up is not the only thing that forgets: a switch to another call, failed or not, forgets the call it last proved.
When the drop was this device's own reconnect after all, the cost is a record that goes stale and is swept 40 s later.
A switch never passes through a leave, so the heartbeat itself forgets the call it last proved when it starts proving another.
A switch that fails ends the call switched from and tells the server so, whether the server refused it (a full room, no permission, the server unreachable) with the session still in the old room, or the SFU connect failed after the session had already left it.
A hang-up in the middle of a switch forgets both the call being joined and the one switched from.

A join waits its turn behind the join before it, and a hang-up asked in between is the newer ask: the queued join opens nothing.
Before that guard, a tap, a second tap and a hang-up in quick succession left a live call with an open microphone that the app showed as left and sent no heartbeat for.

The server restarting mid-call loses heartbeats, live state, rings and notice windows, and keeps the calls: media never touches the server.
Measured against a real restart, both clients kept their connections, their next heartbeat (15 s at most) put them back on record, and mute, leave and rejoin all worked afterwards.
Voice sessions are the exception that needed code: they open on a join webhook that never repeats for someone already in the room, so startup now asks the SFU who is on each call that had a session open and opens one for everyone it lists, under the connection they have now.
That includes a member who reconnected or joined while the server was down, whose webhook nobody received.
A call that began entirely during the downtime is not found, because only channels with a session left open are asked about; its members get sessions at their next join.
If the SFU stops answering part way, the calls not yet asked about keep their sessions closed, and the log says how many.

The SFU restarting is a full reconnect for everyone.
A quick restart had both clients back in about 2 s with mute state intact.
Down for 70 s, longer than the SDK's own 44 s of retries, both clients came back through the automatic rejoin about 27 s after the SFU did, which is the 30 s tail of `VoiceAutoRejoin.defaultDelays`.

An SFU token outlives its 120 s: the SFU renews the token of everyone it accepts.
A client holding a renewed token can rejoin after losing Connect without asking the server, so the join webhook checks View and Connect for every join it reports, and the lock and a module's join hook for one with no token minted in the last 120 s.

On Android the call foreground service must stay up from a drop until the rejoin settles.
Android refuses to start it from the background, so a call that dropped and came back off screen had no microphone.

Not verified here, and needing a real phone: a rejoin racing the previous leave on iOS (the #2427 fix), Wi-Fi to cellular handover, a VPN coming up mid-call, CallKit and the audio session across an interruption (a phone call, Siri), Android audio focus loss, and the Android foreground service rule above.
`docs/PHONE-TESTER-CHECKLIST.md` lists the steps.

## Sync generations

`SyncController` bumps a generation on every stop, fresh start and dispose.
A run superseded mid-flight, such as a sign-out landing during catch-up or a second start racing the first, notices at its next checkpoint rather than finishing and writing stale data into a store a newer run already cleared.
Every await that is followed by a write has to re-check it, including the ones inside the channel refresher, which is why that takes a predicate rather than being trusted to finish quickly.

The ticket mint and the socket connect are network round trips too.
A stop landing inside either used to return from start having already assigned a socket the superseding teardown had run too early to see, leaving it live and applying frames with nothing left holding a handle to close it.
The catch-up, event applier, reconnector and session-end cleanup are separate classes in `sync/providers` that are told whether a given generation is still current.

## The private surface sweep

`crates/slimm-server/tests/it_infra/private_surface/`

One deployment holds a private category with a synced channel, a private voice channel, a thread, a webhook, a file, a direct message and a group, and everything private in it carries a canary word.
A module is installed, approved to schedule and to hear calls, and armed for the private voice channel.
Two sweeps walk `schema/openapi.yaml`, so a route is asked from the day it is documented, with no list to keep up.
Being asked is not the same as being covered: "What the sweep cannot see" below says where the difference is.

- The read sweep sends every GET with every private id in its path, the search routes with every canary as the query, and the message search routes filter-only queries (`pinned`, `mentions`, `has`, `from`) that match the private channel's own message.
  An answer may contain neither a canary nor a private id the request did not name.
- The ask-twice sweep sends every route twice: once naming private ids in its path, query and body, and once naming ids that name nothing.
  The two answers must match, status and error text alike, with a success compared only as a success.
  A difference means the route acted on, or admitted to, something its caller cannot see.

They run for a plain member, for a bot with no permissions, and for a manager holding every permission but ADMINISTRATOR; the read sweep also runs for a member who was in the channel and lost it.
A control run as the admin must meet every canary, so a sweep that stops finding things because the world broke fails too.
A second control asks every GET twice as the admin, who sees everything, and must find a channel's own routes answering a real id differently from a missing one, so an ask-twice sweep that goes blind fails as well.

What the sweep found on 2026-11-19, each now with its own test beside the route:

- Naming a hidden channel on an upload answered differently from naming none, and a hidden channel's ATTACH_FILES overwrite lent an upload to someone who could not see it.
- MANAGE_ROLES read and wrote the overwrites of a channel, and of a category, its holder could not see.
  A deny is not a grant, so the grant ceiling never stopped a manager shutting a private channel's own members out, and on a category the ceiling was the deployment-wide set, so they could let themselves in.
- MANAGE_CHANNELS renamed and deleted a channel its holder could not see, and the rename answered with its name and topic.
- MANAGE_SERVER read, counted and pruned a hidden channel's retention, and listed, renamed, rotated and revoked the webhooks of one.
- MANAGE_CHANNELS was listed every category, private ones included, and renamed, deleted, reordered and filed channels under ones its holder could not see (decision 0011's third pass).
  A category such a holder is listed only as a heading answers rename, move, delete and filing under it as a missing one too, and one holding a hidden sub-category is not theirs to move or delete; both have their own tests beside the sweep (`it_spaces/category_heading_only.rs`, `it_spaces/category_manage_hidden.rs`), since the sweep's world has neither.
  The one existence leak accepted on purpose: a category over a hidden sub-category is listed `manageable: false, fileable: true` and renames where a move answers 404, which says a hidden sub-category is there without naming it (decision 0011's third pass).

The rule they all broke is decision 0011's: a channel's permissions stop at the channel, whatever the caller holds deployment-wide, and only ADMINISTRATOR sees everything.
A route that takes a channel, category or message id therefore answers a hidden one exactly as it answers one that does not exist, before any other validation of the request.

The audit log no longer names a channel or category its reader cannot view.
Both audit logs are kept forever until the owner decides a retention; `run_audit_log_sweep_pass` exists but no sweep runs it.
The sweep still skips that route by name in `mod.rs`, since the manager's own rows stay readable.
The sweep does not reach the websocket, push, voice with a live SFU, or call transcripts, which keep their own tests.
The routes in `NEVER` (`probe.rs`) are not asked, because they end the session the sweep runs with or keep a limit of their own on disk.

### What the sweep cannot see

A review of the first version found five routes it walked past, all settings routes that take a channel id in their body and checked only its kind: a module's schedule channel and call-audio list, the welcome channel, the rules channel, and the storage report's ranked channels.
Each was a MANAGE_SERVER holder reaching a channel they cannot see; each now needs the caller's own VIEW_CHANNEL there (and SEND_MESSAGES where the setting makes something post), and has a test beside the route.
The sweep missed them for three reasons, and only the first two are closed.

- A body that does not parse is refused the same way for both asks, so nothing in it is compared.
  About fifty routes were blind this way, for want of one required field each.
  `loaded_body` now carries every required field, `its_own_fields` holds the shapes two routes disagree on, and the ask-twice sweep fails on any refusal that reads like a parse error (`never_read`) unless the route is in `UNREAD_BODIES` with its reason.
  A new route with a new required field therefore fails the sweep until the field is added.
- A path parameter the sweep had no id for got a channel id and answered 404 before the body was read.
  `candidates` now gives `{moduleId}` the installed module and `{webhookId}` the private webhook.
  Role, emoji, clip, theme, report, export, upload, favourite, source and transcript ids still get a channel id, so the body of a route under one of those is not reached.
- The read sweep finds only what the world holds.
  The world has no report, no export, no call transcript, no schedule channel and no welcome or rules channel set to a private channel, so a GET that would name one of those is not tested here.

Three more limits are worth knowing before trusting a green run.

- A refusal the handler writes itself, before it looks at the ids, is as blind as a parse error and is not detected: a kind that must be one of two words, a list that needs one to five entries.
  Listing every 400 the manager's sweep meets (print `named` in `ask_twice`) shows them; on 2026-11-19 they were favourites, a canvas batch, an interaction form, a module hook, a media slot and the push and schedule settings.
- The sweep changes the deployment as it goes, so a route asked late may meet a public channel or message an earlier route deleted.
  The module is put back before every ask (`keep_the_module`); nothing else is.
- A success is compared only as a success, so a route that succeeds for both asks but acts on the private id for one of them passes.

Known and left: an installed module's `schedule_channel_id` is shown to every MANAGE_SERVER holder in the Dock's module list, and moving a schedule takes the module's overwrite off the previous channel without asking whether the caller can see it.
An administrator who sets the rules channel to a private channel publishes its id to every member through `GET /space/rules`; that is the administrator's choice, not a leak.

## Sync convergence

The local store has two cursors per channel, and each one is a claim.
The message cursor says every message seq through it is either held or gone.
The op cursor says every edit and delete through it has been applied.
A cursor that moves without its claim being true is never corrected, because catch-up only asks for what comes after it.
The rules below are what keep the claims true; each was a bug found by `sync_convergence_property_test.dart` or by reading, and each is pinned in `sync_convergence_findings_test.dart`.

- A live op is written first and its cursor moves second.
  A write that fails then leaves the op ahead of the cursor, and the next catch-up delivers it.
- A channel with no op cursor adopts the server's head only while it holds no messages.
  One that already holds some (a channel that appeared this session and took its first messages live, or one opened before its first catch-up landed) refetches its newest page instead, since ops before that head may name rows it holds.
  That refetch rereads every page from the newest down to the oldest row held, not only the newest one, so history the user paged in stays and an op on it from before the head is still caught.
  It swaps the rows in one write (`MessageStore.replaceHeld`) and moves the op cursor only once the pages are stored, so an open channel is never shown empty.
  The swap only drops rows inside the span the pages cover, or below it once a short page proved the channel's start.
  The pages are written without the covered-row rule below: they are the server's own answer for their span, and where a first write started the cursor is known only to the store that made it.
  A server `reset` still clears first, because its cursor has to rewind.
  It also restarts the channel's paging state (`channelHistoryProvider` and the extras' hydrated ranges), which would otherwise page on from below rows that are no longer held and leave a hole.
- A live op starts a missing op cursor only when it is op 1.
  Any other would start it past ops nobody applied.
- An edit op in a catch-up page at or below the op cursor is skipped.
  Its content is the text as the page was read, and live frames applied since may be newer.
  That check and the write are separate awaits, so `MessageStore.applyEdit` also refuses an edit whose stamp is older than the row's.
- A delete is final, so it is applied whatever the op cursor says: a live frame the cursor covers and a catch-up op at or below it both still drop the row and are remembered.
  Only the cursor move is skipped.
  The op cursor is shared by every tab on the database and the record of recent deletes is not, so a tab that skipped a delete because another tab had applied it would store the message again from a history page read before it.
- A created frame at or below the message cursor is dropped unless the row is held.
  The cursor only passes a message that catch-up delivered, so a missing row was deleted since.
  This is also what stops a second browser tab, which shares the database but not the in-memory record of recent deletes, from storing a message again after the first tab deleted it.
- A row in a catch-up page at or below the message cursor is written only when it is already held, for the same reason.
  The cursor can pass a page still in flight: live frames land first, or the other tab applied its own page.
- Neither of those two rules reaches below where a first write started the cursor.
  A channel with no cursor takes it from the first rows written, whatever brought them: the newest page when the channel is opened, or the answer to a send.
  Nothing older than those rows was delivered, so an older row arriving afterwards (the first catch-up page, a frame held during the connect) is stored, not read as deleted.
  The store remembers that starting point in memory (`cursorStartedAbove`); the property test's model does not exercise it, `channel_screen_day_divider_sync_race_test.dart` and the two tests named for it do.
- A server delete is remembered whatever the row's state, including a send still waiting for its answer.
  A catch-up can deliver the delete of a message whose send request has not answered yet, and the answer would otherwise store it again.
  Only the user dropping an unsent message (`discardUnsent`) is not remembered, because that send may have landed and then belongs in the channel.
- Catch-up moves the message cursor to `latest_seq`, the server's head, once a scope's page is complete.
  A deleted message keeps its seq, so the page alone can end short of the head, and a late frame for one of those deleted messages would otherwise look like the next message.
  The standing seq (what the unread dot reads) does not move with it.

The property test drives a real `SyncController` and store against `test/support/sync_model_server.dart`, a small model of `http/sync.rs` and `http/sync_ops.rs`.
It loses, repeats and reorders live frames, and holds catch-up answers so they land after frames that are newer than they are.
After one quiet catch-up the store must agree with the model: nothing missing above the oldest held row, nothing stale, nothing the server deleted.
A second test runs two controllers over one database, as two browser tabs do, each with its own wire.
That one is held to what a single socket can do (frames in order, a loss drops everything in flight and is followed by a catch-up), because a tab that applies a delete it never saw created is not something a socket produces.
`SLIMM_FULL_FUZZ=1` runs the full seed range.
The two-tab case also runs in a real browser: the e2e scenario in `scripts/lib/e2e_tabs_delete.py` holds one tab's script with the debugger while the other sees a message arrive and go, then lets it replay both frames.
The lifecycle freeze (`Page.setWebLifecycleState`) looks like the natural tool and is not: a headless tab ignores it, and the scenario passed with the rule switched off.
When `sync.rs` changes what a scope answers, change the model with it.

Known gaps, none of them fixed here:

- Where a first write started a cursor (`cursorStartedAbove`) is kept per store, so it is lost on a restart and unknown to a second tab.
  There, a created frame or a row of a `/sync` page still in flight that sits below that start is read as deleted and dropped until the channel is opened, when its newest page fills it.
- Pages written with `CursorAdvance.whenContiguous` (the page on opening a channel or a thread, scroll-back) are outside the covered-row rule and rely on the record of recent deletes alone.
  A tab that never sees a delete, because its frame was lost and the other tab moved the shared op cursor past it before this tab's catch-up asked, still stores the message from a page read before the delete.
- The first-catch-up refetch stops after `channelWindowCeiling` rows.
  Rows held below that are left as they are, unchecked against ops from before the head; no window shows them and the retention sweep drops them.
- Two edits with the same `edited_at` stamp are not ordered; the one written last stands.
- Against a server that predates `latest_seq`, a created frame for a message deleted before a reset read its page is still stored.
- Reactions, poll tallies and thread counts are not sequenced; a reconnect refetches the open channels' pages for them (see `open_channel_rehydrate.dart`).
  Pins are not sequenced either and are not on a message page, so the same reconnect rereads each open channel's pin list (`sync_live_refresh.dart`).
- A send that reached the server, whose answer was lost, and which was then deleted elsewhere is answered as sent when it is retried, because the id still matches the deleted row.

## Pushes outlive the process

A message is stored together with a row in `push_outbox`, in one transaction, and the row goes once the relay has answered.
So a server that is killed in between, or a relay that cannot be reached, delays a push instead of losing it.

- The row holds no text, only what the message does not say itself about whom it wakes, and after a failed try the devices still open.
  The push is made again from the message as it is then, under all rules of that later moment: read, muted, in front, edited, deleted.
- The two quick repeats, for which the relay asks within seconds, are made again in the same way, so no repeat carries a text that was edited or deleted meanwhile.
  Only the first send uses what its caller handed over.
- `@here` means who was connected when it was written, which the row keeps for a message that says it.
- Tried again after 30 seconds, 2 minutes and 5 minutes with a random part on top; no try begins later than 10 minutes after the message.
  Each try is counted before it begins, so a message that ends the server cannot do so for ever.
- A relay that refuses a whole request, or does not answer in 25 seconds, is asked again only on this slow schedule: it may have done its work.
  What it says about a single device is final, except for "retry" and "not attempted".
- A message that a burst has covered keeps its row until the push that stands for it was delivered.
- After a timeout the devices that were not asked yet come first the next time.
- A stopping server first lets its connections and writes end, and may begin a waiting push until then.
  After that it begins none and gives those under way one more second, within its 8 seconds altogether; what that cuts off keeps its row, which names only the devices still open.
- Rows that are answered within 100 ms are taken out in one commit.
- What is given up is logged as a count.
- With push switched off nothing is written, and a start empties the table.
- Rings, "call ended", read notices, voice notices, security notices and admin alerts have no row: most are worth nothing seconds later.

Every push has an id made from the message and the device with a secret of the server.
They go along in the header `X-Slimm-Send-Ids`, in the order of the messages, so that a relay can drop one it already sent.
A relay that does not know the header ignores it.

## Account scopes

`AccountRoot` keeps an `UncontrolledProviderScope` mounted for every container the `AccountHost` tracks, and only the active one has the app under it.
Never mount a container under a scope that can unmount while the container lives on, unless another scope for it stays mounted.

Riverpod 2.6 queues provider refreshes and `autoDispose` disposals in the container's scheduler.
With a scope mounted, the scheduler hands the queue to the scope's element, which runs it on its next build.
If that element unmounts first the queue is dropped, and the scheduler still believes a run is pending, so it never asks for another.
The container then keeps every `autoDispose` provider it ever built and stops telling listeners about a derived provider that changed.

The root's scope is the only scope a container has.
A row that names another account, in the switcher, the call pill or the share step, is a `ServerIdentity`: it listens to that account's container with `container.listen` and mounts nothing.
It used to mount a second scope, and that is not safe.
Riverpod hands a queued run to every scope of a container and the first one to build runs it.
A switch unmounts the app tree in the frame it happens, so the second scope never built and kept the run; the next thing the container queued, which the unmount itself causes, found it still held and a debug build stopped with "Only one task can be scheduled at a time".
Re-pointing a scope at another container fails the same way, since Riverpod registers a scope on mount and unregisters it on unmount only.

A widget that listens to a container it is not under has two things to mind, both in `from_container.dart`.
That container's scope refreshes it while building, and nothing outside the scope may be marked then, so a change heard during a build is taken after the frame.
The check reads the scheduler's phase: `BuildOwner.debugBuilding` is set inside asserts only, so in a release build it is always false.
And the root lists the active scope first, so a tree torn down in order lets go of the other containers while their scopes still stand; a container with no scope falls back to a timer, which a widget test reports as pending.

A container's queue runs on a frame, and a window hidden to the tray draws none.
A listener that must act then listens to a select off the notifier (`voiceFlagsAtOnce`, `appFocusedAtOnce`), never to a provider derived from it.
Inside such a listener the derived provider has not caught up yet, so read the select there too.

`test/features/accounts/account_root_scope_test.dart` holds the cases for the queue: disposal after leaving, disposal and refresh after coming back, refresh while out of view, an account out of view whose name was shown and hidden again, and leaving an account whose own name is on screen.
`account_root_call_test.dart` holds the call state reaching the host with no frame drawn, and `server_identity_test.dart` the row.
The multi-account widget tests mount the real root through `HostRoot`.
The soak harness's smoke run (`docs/soak-harness.md`) fails on the same fault, as live-event listeners that keep climbing.

## The browser database across tabs and builds

Every tab of one browser shares the local database through one worker, and a browser runs one shared worker per URL.
Two rules keep it that way.

- The worker's URL is keyed on the file's own sha256 (`web_assets.dart` in `packages/data`), never on the app's build id.
  From 2026-11-24 it carried the build id, so two tabs either side of a deploy ran two workers on one database: Firefox refused the second one's files, and Chrome let both write over each other's pages.
- Before it opens the database a tab claims it with a Web Lock that names the worker file and the schema version (`database_claim.dart`).
  A tab that meets a claim of another version stops with "Another slim-m tab is using the saved channels" and touches nothing, because a second worker damages the file and drift does not migrate a database that is already open.
  A tab from before the claims holds only `slimm-tab-open`, without `slimm-tab-claims-database`, and counts as another version.
  A browser without shared workers gives every tab a worker of its own, so there only one tab may have the database.
  Drift also gives a tab a worker of its own when the shared one's download fails, without an error.
  That open is thrown away and tried again; only when every retry ends the same way does the tab go on alone, and it then takes the claim of a tab that shares with nobody.

The page downloads `drift_worker.js` and `sqlite3.wasm` itself before it opens the database (`cacheDatabaseFiles`), so the worker finds both in the browser's cache.
Drift hands the page a connection only once the worker has loaded SQLite, so a tab reloaded during that download has nothing to close.
The shared worker then counted the old page as still connected and answered every other tab with the failed download until all of them were closed.

Drift must stay at 2.35.1 or later.
From 2.34.2 to 2.35.0 a browser that keeps the database in IndexedDB (Chrome among them) stored a finished transaction only at the next write outside one, so a tab closed before that lost it.
A draft is written in a transaction and is often the last write before a tab closes; `e2e/src/tests/local-database.spec.ts` covers it, since no unit test runs the worker.

A send that waits for an upload keeps its text on disk under the id of the tab that holds it (`channel_drafts.dart`).
A tab takes back its own rows after a reload, and another tab's only when no other tab is open, because that tab may still send the text.

A browser stores a new database piece by piece and its schema version last, so a tab closed during its first open leaves tables without a version.
Creation therefore only adds what is missing, whichever build began it.

Once it is open the file is checked with `PRAGMA quick_check(1)`, which took 0.04 s on a 64 MB file natively.
Damage is SQLite's own word for it (`SQLITE_CORRUPT`, `SQLITE_NOTADB`, or a finding of that check); a lost download, a lock and a storage fault are retried and never clear anything.
A damaged database is deleted only while no tab holds a claim on it.
Drafts, unsent messages with their files and personal canvas layouts are read out first and written to the fresh database, and the notice at the top of the app says whether they were kept or lost.

## Pictures in memory

Three things are held for a picture: its file, its decoded pixels, and for an animation the codec that plays it.
Flutter's picture cache (`imageCache`) is limited by weight, but by itself it counts only the pixels of one frame.
Measured on 2026-12-29, 600 avatars grew the Linux app by about 350 MB while the cache counted 26 MB, and 30 gifs of 2.3 MB stayed after their channel was left.

### The key holds no file

A `MemoryImage` is its own cache key, so every cached picture kept its whole file alive.
`BoundedMemoryImage`, `SizedPicture` and `CoverResizeImage` key by a `PictureKey` instead: the name of the file, given by the provider that read it (`namePicture`), or a weak reference to the bytes where nobody named them.
A name contains the server's scope, so the same person in two Spaces is two pictures.
It must belong to a file that never changes, which holds because avatars and icons carry the time they were set and attachments their id.
Two reads of one file therefore share one decode, and scrolling back finds it although the bytes were let go in between.

### Animations

An animation keeps its file and two frames for as long as it can play, so `PictureCompleter` reports that as its weight.
Animations nobody sees may hold a sixth of the picture cache together; past that the longest unseen is let go.
The limit follows the picture cache's own setting, so a small cache keeps few.
What stays is the still first frame in the cache and the file on disk, so a gif scrolled back to shows its still at once and moves a moment later, without asking the server.
In a browser the file comes from the browser's own cache.
A gif in an unfocused window or behind a sheet counts as unseen too, but its widget still holds it.
`ResumedPicture` gives that widget the same decoder back, whatever the cache let go in between, so a gif on screen never starts again.

### Files

`FileKeepAliveCache` keeps the files read last by weight, with a lower limit on phones, where the system closes an app that holds too much.
The newest file is always kept, or one larger than the limit would be read again at every look.
An original of up to half the disk cache is written to disk, since memory lets the large ones go first.

### The size a picture is decoded at

An avatar or icon is baked into its shape at 3 pixels per logical pixel, or the screen's own density if that is higher, and decoded at one and a half times that.
Looked at beside a Lanczos copy of the source at densities 1, 1.5, 2 and 3: at one times the bake fine detail turns to grain, and at the six times used before no difference shows.
The shorter side is what counts, because the shape crops a square.

The fullscreen viewer decodes a still at the size of the screen and again at 2, 4 or 8 times that once somebody zooms in, up to the whole picture.
The smaller one stays drawn until the larger is ready, and the larger is let go when the zoom ends.
If the larger cannot be decoded, the smaller one stays.
The size goes up in steps of 512 pixels, so a window being resized rarely decodes again.
A PNG is decoded at half its size or whole, never smaller: the engine skips pixels past a half, and thin lines and text in a screenshot went with them.
JPEG and WebP decoders average the pixels themselves.

### Keeping a row's height

An attachment does not say its size, so the app remembers the sizes it has seen (`steady_picture_box.dart`).
While a file is read again or decoded, the row keeps the room the picture will take.
Pictures of embeds and link previews do the same.

### What the server stores

A profile picture, Space icon or banner sent as PNG is stored as a JPEG of quality 90, or as lossless WebP where that is smaller or the picture is see-through.
Moving pictures, JPEGs that fit and PNGs under 32 KB stay as they came, and so do the pictures stored before this.
So does a PNG that fits and has colours of its own: a profile, `cICP`, or `gAMA` or `cHRM` without `sRGB`.
A bot that asks the Discord-compatible addresses for `.png` or `.jpg` gets a PNG where the stored file is WebP, because many picture tools read no WebP.
