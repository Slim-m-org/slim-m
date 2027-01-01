# Dependency rationale

Why the dependencies are the ones they are, and why their feature sets are cut the way they are.
Most of this file is the Rust server; the client section at the end covers `pubspec.yaml` holds that are not self-explanatory.

Neither a `Cargo.toml` nor a `pubspec.yaml` has a doc-comment mechanism and a plain comment in one is capped at two lines, so anything longer lives in this file and the manifest keeps a short note pointing at it.
Library-level decisions taken during the validation pass are in [decisions/0003-library-decisions.md](decisions/0003-library-decisions.md); this file is the running detail for the manifests themselves.

Shared versions live in the workspace `Cargo.toml` so every crate stays in lockstep.

## Auth primitives

`argon2`, `sha2` and `base64` are all long-established audited crates from the RustCrypto and BurntSushi families, not fresh single-maintainer projects.
They cover Argon2id password hashing, SHA-256 token hashing, and URL-safe base64 for the opaque token secrets.

`rand_core`'s `getrandom` feature turns on its OS entropy source (`OsRng`), which both the Argon2 salt and the opaque token secrets draw from.
This is the same `rand_core` that argon2's `password-hash` uses, so the feature simply unifies onto it.

## hmac

HMAC-SHA256 for the LiveKit access tokens, which are HS256 JWTs.
They are only ever signed here, never verified, so none of the JWT verification pitfalls (`alg=none`, algorithm confusion) are in play, and a full JWT library would be carrying parsing code this never runs.
It is the same RustCrypto family as `sha2`, and was already in the tree transitively.

## totp-rs

The RFC 6238 arithmetic for the optional second factor (decision 0048), rather than hand-rolling HOTP truncation over `hmac`.

Default features are empty and only `otpauth` is turned on, for the `otpauth://` provisioning URI an authenticator app scans.
`gen_secret` is deliberately left off: it would pull a second `rand` into the tree, and the secret is minted from the `rand_core` `OsRng` that already backs every other secret here.

It is on the 5.x line, which rides the `hmac`, `sha1` and `sha2` versions already in the tree and adds only `base32` and `constant_time_eq`.
6.0 moves onto `hmac` 0.13 and `crypto-common` 0.2, which could not resolve beside the old `crypto_box` pre-release pin (see below).
That pin is gone and 6.0 now resolves, so moving to it is an ordinary upgrade rather than a blocked one.

## sqlx

The SQLite pool, the compile-checked `query!` macros and the embedded migrations, built with `runtime-tokio`, `sqlite`, `migrate` and `uuid`.

It is on 0.9 (since 2026-11-18).
0.9.0 still capped `libsqlite3-sys` below 0.38, which bundles SQLite 3.51; 0.9.1 widened the range to below 0.41, and the lockfile holds 0.40.0, which bundles SQLite 3.54.1.
That clears RUSTSEC-2026-0459 (uninitialised page-cache memory when a database and a crafted `-wal` with a different page size are opened together, fixed in SQLite 3.54.0), so `deny.toml` no longer ignores it.
`libsqlite3-sys` is patched to `vendor/libsqlite3-sys`, which compiles SQLite3 Multiple Ciphers 2.8.0 (`sqlite3mc-src`) in place of stock SQLite, for the encrypted database of [decision 0157](decisions/0157-encrypt-server-database.md).
That release wraps the same SQLite 3.54.1, with the options the original crate gives it, and adds about 0.4 MB to the binary.
The server names the crate too, only to hand a key over through `sqlite3_key_v2`.
The advisory check looks at crates from the registry, so it no longer sees this one: when an advisory for `libsqlite3-sys` or SQLite appears, raise `sqlite3mc-src` to a release that wraps the fixed SQLite.
When sqlx moves to another `libsqlite3-sys`, copy that version's bindings into the vendored crate; the build fails until then.

0.9 refuses a `query()` whose text is not a `&'static str`.
Where the server builds SQL at run time, the text comes only from constants or from identifiers already validated (the module data store's schema, `module_runtime/data_schema.rs`), every value is bound, and the call wraps the text in `AssertSqlSafe` so the exception is visible in review.
Module code never reaches statement text.

Migration checksums did not change: both lines store a SHA-384 of the file, and nothing here sets the 0.9 `sqlx.toml` option to ignore characters.
Checked 2026-11-18 by seeding a deployment with the 0.8 server (an account, a message, a sealed TOTP factor), reopening it with the 0.9 server, rolling back to 0.8 and forward again: `_sqlx_migrations` was untouched, and the TOTP sign-in and the message worked each time.
The offline cache (`.sqlx/`) is written by the 0.9 macros, which also record each column's origin table there, so the `sqlx-cli` that runs `prepare` does not change it: 0.8.6 and 0.9.1 write the same files (checked 2026-11-19), and CI pins 0.9.1.
A `.sqlx/` file made on a branch still on 0.8 lacks those origins, merges without a conflict, and then fails `prepare --check`; run `prepare` again after such a merge.

## curve25519-dalek

Named directly only to refuse the few X25519 keys that give everybody the same shared secret, when an app brings its card for an encrypted call (docs/call-encryption.md, section 5.1).
It is the version `crypto_box` and `ed25519-dalek` already bring, with no features of its own.
The server never handles a call's secret.

## crypto_box

Anonymous sealed boxes (libsodium `crypto_box_seal`, X25519 plus XSalsa20Poly1305) for the content-free push envelope.
`crypto_secretbox`, which it already pulls in, is the XSalsa20Poly1305 that seals TOTP and module secrets (`data_key.rs`).

Both are on their stable lines, 0.9.1 and 0.1.1, which already have the `seal` API.
Until 2026-11-18 they were exact-pinned to the 0.10.0-pre.0 and 0.2.0-pre.0 pre-releases, which require `crypto-common` 0.2.0-rc.4 and `curve25519-dalek` 5.0.0-pre.1.
A pre-release satisfies nothing outside its own pre-release line, so that pin blocked every crate that moved to the stable `crypto-common` 0.2 or `curve25519-dalek` 5: `totp-rs` 6, `ed25519-dalek` 3, and `sqlx` 0.9 (whose migrations hash with `sha2` 0.11).
The stable lines sit on `crypto-common` 0.1 and `curve25519-dalek` 4, which cargo keeps beside the newer ones.

The swap changes no bytes.
Checked 2026-11-18 with a throwaway crate holding both versions: secretbox output was identical for sixteen lengths from 0 to 4096 bytes, across the keystream block boundaries, sealed boxes were identical given the same random stream, and each version opened the other's output.
`data_key.rs` keeps a value sealed by the pre-release as a test, so secrets already in a database still open.
The push fixture that the iOS extension's XCTest reads was regenerated with 0.9.1 (`push_envelope_fixture.rs`), and the system libsodium opened every case in it.

## reqwest

The push relay HTTP client.
`rustls-tls` rather than the default `native-tls`, so the static musl release binary and the distroless image never need OpenSSL.
Its ring crypto provider needs only a C compiler, not cmake, so it fits the existing Alpine builder unchanged.

`url` is already pulled in transitively by reqwest.
It is named explicitly so the push relay URL's scheme and host can be validated at startup without hand-rolled parsing.

## lettre

SMTP, for the codes of the mail step ([decision 0172](decisions/0172-join-checks.md)).
Speaking SMTP oneself is a small job until STARTTLS, logins and dot stuffing come in, and each of those has been a security hole in other clients.

Default features are off.
What is on is the SMTP transport over tokio and rustls with `ring` and `webpki-roots`, all of which reqwest brings anyway.
The message builder is left out, since our mails are two fixed texts and `mailer.rs` writes their few headers.
The connection pool is left out too: a Space sends a mail now and then.

## ed25519-dalek

The server's long-lived identity keypair, behind the trust-on-first-use fingerprint.

Features are cut to `zeroize` only: no `std`, no `rand_core`, no `fast` (precomputed tables).
Nothing here signs anything yet, and deriving the keypair then storing the public half at boot is the only operation this crate performs.

It is on 2.x.
3.0.0 depends on curve25519-dalek's stable 5.0.0, which could not resolve beside the old `crypto_box` pre-release pin; that pin is gone and 3.0.0 now resolves, so moving to it is an ordinary upgrade.

## jiff

The notification schedule (`docs/decisions/0033-notification-schedule.md`) needs a real IANA time zone database to evaluate a per-weekday window correctly across a daylight-saving transition; a fixed UTC offset, which is all quiet hours ever stored, is exactly the bug that decision replaces.

Built with `default-features = false` plus `std` and `serde`.
The whole IANA database is in the binary, since the release image (`gcr.io/distroless/static-debian12`) ships no `/usr/share/zoneinfo` for a runtime `TZDIR` lookup to find.
It comes from `jiff-tzdb`, a build dependency: `build.rs` deflates it from 202,414 to about 48,000 bytes and `src/time_zones.rs` reads a zone when it is first asked for.
So ask `time_zones::time_zone` for a zone; jiff's own `TimeZone::get` knows none in the shipped image.
`chrono-tz` was the obvious alternative and was rejected only because this project has no existing `chrono` dependency to piggyback on; see the decision record for the full comparison.

## image

Decodes an uploaded JPEG, PNG or WebP and re-encodes a bounded-size preview for `GET /attachments/{id}?w=N`, so an inline tile does not download the original (`crates/slimm-server/src/media/preview.rs`).
Built with `default-features = false` and only `jpeg`, `png` and `webp`: no GIF (animated pictures are always served as the original), no AVIF, no TIFF, so the decode surface and the binary stay small.
Everything is pure Rust, so the static musl build needs no C library.
The `webp` feature only encodes lossless, so a preview is a JPEG (quality 72) for photographs and a lossless WebP for pictures with transparency or flat graphics, whichever is smaller; the type is in the response `Content-Type`, so a lossy WebP encoder can replace it later without a client change.
Decoding holds a whole raster in memory, so previews are generated one at a time, refuse sources over 40 megapixels or 48 MiB, and cap the decoder's allocation, to stay inside the 512 MiB container.
An upload starts deriving every size bucket from one decode as soon as it is stored, so the first viewer usually finds the preview waiting.
A whole-pixel box average (`media/preview_scale.rs`) runs ahead of the exact resize, because the exact filter alone cost more than the JPEG decode on a 24 megapixel photo.

## resvg and ttf-parser

Draw a picture of a canvas board for `GET /channels/{id}/canvas/render` (`docs/decisions/0147-canvas-render.md`): the server writes an SVG from the stored objects and resvg rasterises it to PNG on request.
Built with `default-features = false` plus `text` (usvg's text layout and font database) and `raster-images` (decoders for the pictures a board embeds), pinned to an exact version.
System fonts and memory-mapped fonts stay off: the one font used, IBM Plex Sans Regular under the SIL Open Font License, is compiled in from `src/canvas_render/fonts/` with its licence beside it.
The tree is pure Rust, so the static musl build and the distroless image need nothing new; `cargo deny check licenses` needs no new allowance.
`ttf-parser` was already in the tree; it is named directly to read glyph advances when wrapping note text.
The SVG parser is configured so a file path in an `href` is never read.

## lopdf, libc and tokio `process`

lopdf extracts the text layer of an uploaded PDF for search (`crates/slimm-server/src/attachment_text/`).
It inflates every flate stream with no output bound, so a small file can ask for gigabytes; the server therefore never parses in its own process.
The sweep re-runs the same binary as a child (`slimm-server --extract-pdf-text`, PDF on stdin and text on stdout), one at a time, and the child sets `RLIMIT_AS` (192 MiB, well under the container limit) and `RLIMIT_CPU` (15 s) on itself through `libc::setrlimit` before reading a byte.
The parent kills it after 20 s of wall clock.
A PDF the child cannot parse inside those limits is recorded as having no text, and the log says whether it was the resource limits, the clock or an ordinary failure.
The 8 MiB upload cap is what bounds the input: an 8 MB, 100-page PDF extracted fine in the musl image under the 192 MiB limit, while a file that inflates far past its size (a flate bomb) does not fit.
An unusually image-heavy PDF near the cap may still hit the limit and go unsearchable; raise `MEMORY_LIMIT_BYTES` if the log shows honest files doing that.
`main` dispatches that argument before any runtime exists, because a multi-threaded runtime plus jemalloc arenas map more address space than the limit allows.
`libc` is already in the lockfile through tokio; `tokio`'s `process` feature spawns and kills the child.
The same binary is used so the distroless image needs no second executable or shell.

lopdf is a patched copy in `vendor/lopdf`, because the published one costs half a megabyte that no PDF needs.
Its `README.md` says what differs and what to do when lopdf moves on.

## tikv-jemallocator

The server binary's global allocator, set in `crates/slimm-server/src/main.rs`.
The shipped image and the release binaries are static musl builds, and musl's own allocator is slow under a multi-threaded runtime: measured 2026-10-07 with `scripts/loadtest.py` (100 listeners, 50 senders at 5 messages a second, the marginal server CPU between 10 and 40 messages per sender, three runs each, same commit), musl cost about 260 microseconds of processor time per delivery against 87 for a glibc build.
With jemalloc the musl binary costs about 92, so the shipped image now does the work of the glibc one.
The 2026-10-01 performance audit's 88 microseconds was taken on a glibc dev build, which is how the musl gap went unnoticed.

Two alternatives were measured on the same runs and rejected.
mimalloc idled at 35 to 47 MB against a 30 MB budget, from its per-thread heaps across Tokio's workers.
Keeping musl's allocator keeps the lowest memory (12 MB idle, back to 18 MB after load), but at three times the processor.
jemalloc idles at 17 MB and settles at 39 MB after 1.2 million deliveries, against 18 MB for musl's: about 20 MB more after a heavy burst, for a third of the processor.
Its config is compiled in (`_rjem_malloc_conf`): a background thread and one-second decay, so a burst's freed pages go back within a second or so.
A glibc build without it kept 60 MB after the same burst, and never returned it.

Three more settings are for many mostly idle servers on one machine.
By default jemalloc makes four arenas per core, so on 32 cores every thread of the server had one of its own, at about 250 KB of bookkeeping each: 13 of the 21 MB that jemalloc held in an idle server.
`narenas:2` lets all threads share two, and `tcache_max:4096` with `lg_tcache_nslots_mul:-1` keeps less in the caches of threads that sleep.
Measured 2026-12-25 with static musl builds on a database of 6,000 messages, five starts each, as private memory without the program's own file: 22.3 MB fell to 16.4 five minutes after the start, and 39.6 to 25.4 five minutes after a burst of 4,000 messages.
Held to four cores, where there are fewer arenas to save, it was 18.3 to 15.2 and 24.5 to 21.2.
Messages sent per second stayed the same with 8 and with 32 senders.
The connection that `store/log_folding.rs` closes at rest is in these numbers, with 0.1 MB on 32 cores and 0.6 on four.

jemalloc fixes its page size at build time and refuses to start on a kernel whose pages are bigger.
The arm64 image and release binary therefore build with `JEMALLOC_SYS_WITH_LG_PAGE=16` (64K), since 16K page kernels (the Raspberry Pi 5's default) and 64K ones (some arm servers) are both real self-host targets; amd64 pins the native 12 (4K).
The image's builder stage gains `make`, which `tikv-jemalloc-sys` needs to build the bundled jemalloc.

## An idle server

A server nobody uses should not wake the processor, because many of them share one machine.
Measured 2026-12-25 with static musl builds over ten quiet minutes on 32 cores, an empty database: 1986 wakeups and 49 ms of processor time a minute fell to 118 and 2.2 ms.
With 8 clients connected and saying nothing: 2050 and 51 ms fell to 320 and 3.5 ms.
Resident memory did not move (33 MB idle, 36 with the clients).

All of it came from timers; with every periodic task off the server woke 5 times a minute, and jemalloc's background thread only follows what they allocate.
A scene redraw looked up its two queries every second, which was about half.

A sweep for work that somebody has to create first sleeps until there is some (`sweeps/when_due.rs`).
It keeps the ticks it had, so nothing runs later than before.
Whoever creates the work rings the sweep's `Alarm` after storing it: a new writer of such work must do the same, or the sweep only finds it ten minutes later.
The admin alert monitor looks every five minutes instead of every 30 seconds while nobody is connected.

## The release profile

`opt-level = "z"`, LTO, one codegen unit, stripped, and `panic = "unwind"` so a request panic answers 500.
The brief treats binary size as a budget for a self-host binary, and `server-ci` enforces it at 36 MiB.
The check is an early tripwire for an accidentally pulled-in heavy dependency; the product ceiling in docs/STRATEGY.md is far higher (under 60 MB, 80 MB at most).
It moved from 30 to 36 MiB on 2026-12-23 (owner decision), when the Discord import and the bot API took the glibc build to 33,198,352 bytes, after the cuts below.
It moved from 22 to 30 MiB on 2026-11-16 (owner decision), when the soundboard's starter clips, compiled in, took the glibc build to 23,239,288 bytes; the clips were also re-encoded to 96 kbps mono, about 460 KB for all twelve.
It was 20 MiB until v123 (2026-11-03), which reached 21,020,600 bytes with no new heavy dependency: about 450 KB of its own theme store, call audio, uplink test, canvas batch and module display code on top of 20,568,760 on main.

The Discord-compatible API took the glibc build from 30,105,416 to 35,067,208 bytes (2026-12-23), nearly all of it own code: its types, routes and gateway.
These changes gave back 3.4 MB on that build without making anything slower:

- One resizer: the image compressor names the two pixel types it has, so `fast_image_resize` is not built for every other. And `wasmi` comes without `wat`, so a module in wasm's text format is refused. Together 2,356,352 bytes.
- Packed relocations (`.cargo/config.toml`), 1,040,696 bytes. Only for musl, which is what is shipped: glibc before 2.36 does not start a program linked that way.
- One loop for the background sweeps, and the large parts of a bot's message read by one piece of code each; not measured alone.

The shipped musl binary was 31,534,424 bytes after them.

### Embedded texts are deflated

`build.rs` deflates the migrations, the bundled font and the emoji and word lists, and `src/packed.rs` inflates each on first use.
The migrations are read at every start and the rest only when first asked for.
The migrations keep their text and therefore their checksums, which `db/migrations.rs` holds against `sqlx::migrate!` in a test.
Measured 2026-12-28 on the static musl build: 37,386,176 to 36,882,624 bytes.
The soundboard's clips are MP3 already and stay as they are.

### The cuts of 2026-12-30

The release after 0.176 would have been 38,017,280 bytes, over the 36 MiB, with the Discord sync still to come.
Measured on the glibc build `server-ci` gates:

| change | bytes less |
|---|---|
| lopdf's glyph names as a table and UTF-16 without `encoding_rs` (`vendor/lopdf`) | about 520,000 |
| time zones deflated | about 150,000 |
| `--icf=all`: the linker keeps one copy of functions that compiled to the same bytes | 258,048 |
| no unwind tables for C code (`.cargo/config.toml`) | about 247,000 |
| crates' source paths without the folder of the registry | about 65,000 |
| one sort (`arrange.rs`) and one task harness (`blocking.rs`, `sleep/work.rs`) for each result | 782,208 |

Together 38,017,280 to 36,006,144 bytes.

`build.rs` of the server asks for `--icf=all`, because GNU ld, which the musl toolchains use by default, cannot fold.
`--icf=safe` saves nothing: rustc does not mark the functions whose address is taken.
With `all`, two functions may share an address, so do not tell functions apart by their pointers.
A profiler's stack ends at a C function now; set `CFLAGS_x86_64-unknown-linux-gnu` to nothing to profile SQLite.

Generic code is compiled again for every type and closure it is used with.
Use `arrange_by` and `arrange_by_key` for a short list, `blocking::blocking` for work on a thread and `sleep::work::spawn` for a task, and the standard ones only where a list has many thousands of items.

### The second cuts of 2026-12-30

The joined work of the next release took the same glibc build to 38,197,504 bytes.

| change | bytes less |
|---|---|
| `tracing` without its `log` records (`vendor/tracing`), measured on its own | 427,776 |
| spawned futures boxed (`blocking::detached`, `blocking::boxed`), and the sorts and collected `BTreeMap`s that were left, measured together | 685,568 |

Together 38,197,504 to 37,084,160 bytes, 664,576 under the budget.

Tokio compiles its part of a task for every type of future it is handed, about 4 KB each.
So use `blocking::detached` where `tokio::spawn` would do, and `blocking::boxed` for a future that goes into a `JoinSet`.
Neither keeps a Space awake; work that must is still for `sleep::work::spawn`.
Collecting pairs into a `BTreeMap` sorts a copy with the standard sort, so use `arrange::map_of` for a short one.

### SQLite without FTS3 and dbstat

The bundled build turns FTS3 and the dbstat table on, and no schema uses either: search is FTS5.
`.cargo/config.toml` turns them off, 107,264 bytes on the same build.

### Dependencies built for speed

Size-optimised code runs the CPU-bound dependencies slower, so `[profile.release.package]` builds a few of them at `opt-level = 3`: `zune-jpeg`, `zune-core` and `image` (JPEG decode and the preview resize), `sha2` (attachment hashing) and `wasmi`, `wasmi_core` and `wasmi_ir` (the module interpreter).
They cost 260,768 bytes, 21,441,904 to 21,702,672 on the glibc build `server-ci` gates, which left 1,366,000 bytes under the 22 MiB budget of the time.

Measured 2026-11-10 with a throwaway benchmark that called the server's own entry points on one thread: `media::compress` on a synthetic 12 MP JPEG, an `image` decode and 800 px resize, a 30 million iteration wasmi loop, SHA-256 over 128 MiB, `Auth::hash_password` and 100,000 sqlx point reads.
Each build ran seven times, three rounds interleaved against the baseline; the box was shared, so absolute times moved about 25% between rounds, but every ratio below held.

| path | opt-level z | opt-level 3 |
|---|---|---|
| 12 MP JPEG compress | 495 ms | 225 ms |
| 12 MP JPEG preview (decode and resize) | 645 ms | 115 ms |
| SHA-256, 128 MiB | 220 ms | 50 ms |
| wasmi, 30 million loop iterations | 270 ms | 180 ms |

The compressed photo and the PNG came out the same size either way.

Measured and left at `z`, with the binary's growth when the crate is built at `opt-level = 3` on its own:

| crates | what changed | size |
|---|---|---|
| `argon2`, `blake2` | argon2id at 12.7 ms against 12.9 ms, inside the noise | -4,416 |
| `jpeg-encoder`, `fast_image_resize` | no change once `zune-jpeg` was fast: the JPEG decode was the cost | +2,752, +16,512 |
| `jpeg-decoder` | no change, built with the two above | not sized alone |
| `png`, `fdeflate`, `miniz_oxide`, `image-webp`, `oxipng`, `libdeflater`, `libdeflate-sys` | PNG compress 6% faster | +87,520 together |
| `libsqlite3-sys` | no change on 100,000 point reads and an aggregate | +1,031,680 |
| `tikv-jemalloc-sys` | allocator speed was not measured | +211,328 |

Every crate tried, built at `opt-level = 3` at once, reached 23,064,240 bytes: 4,432 under the budget.
Re-measure before adding a crate to the list, since each release moves the headroom.

### wasmi runs its loop, not its tail calls

`wasmi` is built with `portable-dispatch`.
Its default in an optimised build is faster: each instruction's function calls the next one, and the compiler is expected to turn that call into a jump.
Stable Rust does not promise that, and wasmi picks the mode by optimisation level, debug assertions and processor only.
With this profile's LTO off and 16 codegen units, 1,137 of the 1,138 functions scanned did not end in a jump, and nearly every instruction a module ran took about 100 bytes of the thread's 2 MiB stack, so a long run overflows it.
The shipped profile did compile to jumps on amd64 and arm64, but only the optimiser's choices kept it so.
The loop needs no such luck: a run took about 5 KB of stack in every case tried.

Measured 2026-12-23 with the official word filter on one thread, amd64, best of 60 runs, the median of three rounds on a shared machine:

| what the filter checks | fuel | tail calls | loop |
|---|---|---|---|
| 5 words, 60 characters | 224,126 | 0.13 ms | 0.22 ms |
| 100 words, 60 characters | 2,061,869 | 0.46 ms | 1.18 ms |
| 100 words, 4,000 characters | 4,417,245 | 1.11 ms | 2.96 ms |
| 3 patterns, 60 characters | 8,110,942 | 2.25 ms | 4.75 ms |

Going back needs a check of the built image on both processors that no instruction leaves a frame behind.

Dev and test builds stay at `opt-level = 0`, except `[profile.dev.package.argon2]` at `opt-level = 3`.
Each account a test registers hashes a password, and each sign-in checks one.
At `opt-level = 0` one hash of the production parameters took about 200 ms; at 3 it takes about 9 ms.
Measured 2026-11-17 with `cargo nextest run --workspace --test-threads 4` on a shared 32-core box: 355 s to 189 s of wall time, 1,420 to 755 test-seconds, and `it_accounts` alone 320 to 57 test-seconds.
At that time every `Auth` a test built hashed a decoy password as well.
Building `blake2` at 3 as well measured no further gain.

## Dev dependencies

`tower`'s `ServiceExt::oneshot` drives the HTTP round-trip tests in-process without binding a socket.
`tokio-tungstenite` is a real WebSocket client for the two-client fan-out test.
`tokio`'s `test-util` feature gives `src/sweeps/tests.rs` a paused clock, so the wait-first timing of the background sweeps is checked without waiting; it adds no crate.

`jsonschema` backs `tests/it_infra/response_contract.rs`, which validates real responses against `schema/openapi.yaml`.
An OpenAPI 3.1 schema object *is* a JSON Schema 2020-12 schema, so a general JSON Schema validator checks it directly, rather than a hand-written copy of each shape drifting alongside the real one.
`default-features = false` drops the file and http `$ref` resolvers, and the reqwest and aws-lc-rs they drag in: every `$ref` in that document is a local pointer into the one document.

`serde-saphyr` turns the schema into a `serde_json::Value` the validator can compile, and loads it for the other schema-reading tests.
It is pure Rust; it replaced `serde_yaml_ng`, whose `unsafe-libyaml` dependency is unmaintained (RUSTSEC-2024-0449, issue 2154).

## Client holds

### `package_info_plus` was held at 9.x, and is not any more

Kept here because the reason is not obvious and the trap can recur.

9.x was held because 10.x moves to `win32` 6, while every other Windows-only package in the tree sat on `win32` 5: `device_info_plus` (which `livekit_client` pulls in), `flutter_secure_storage_windows`, and `win32_registry`.
The non-obvious part is that this was never a Windows-only concern: those libraries type-check on a Linux build even though none of their code ever runs there, so a `win32` major mismatch is a hard build failure on every platform.

`file_picker` 12 and later need `win32` 6, so the whole tree moved rather than the hold being lifted on its own merits.
That is also why `device_info_plus` carried a `dependency_overrides` entry while `livekit_client` pinned `^12.3.0`; `livekit_client` 2.11 allows 13.x, so the entry is gone.
That override was checked rather than assumed - see the pull request that introduced it - but it is the thing to look at first if voice starts misbehaving on a client build.

If a future conflict looks like this again, the wrong move is still to bump the other `win32` packages: they follow `livekit_client`, not preference.

### `audioplayers`, for the notification chimes

The client had no audio-playback dependency at all before the notification-sound slice (Phase 8): `assets/audio/` held seven synthesised WAVs and nothing played them.

Three real candidates, checked rather than assumed.
`just_audio` has no native Linux desktop support at all (would need the separately-maintained `just_audio_mpv`), which fails this project's own bar: Fedora KDE Plasma Wayland is where the client is validated day to day, not a release-only target.
`soundpool` has no Linux plugin either (android, ios, web, macos only, per its own pubspec), same failure for the same reason.
`flutter_soloud` covers Linux, but through a bundled native C++ library compiled via FFI - exactly the shape (a bundled native capturer, not a system library) that this project's own screen-share segfault-on-Wayland trap came from, and a newer, smaller-audience package than the alternative.

`audioplayers` (github.com/bluefireteam, published under `blue-fire.xyz`, a verified pub.dev publisher) is cross-platform including Linux desktop through `audioplayers_linux`, which wraps GStreamer - a system library already present rather than something newly compiled into the app, the same shape flutter_webrtc's own Linux plugin already uses safely in this codebase.
It is also the one of the three that exposes the iOS audio session category directly (`AudioContextIOS`), which is what lets a chime ask for `.ambient` rather than interrupting or ducking whatever else is playing - see `client/packages/app/lib/src/audio/notification_sound.dart`'s own doc comment for why `.ambient` specifically, and why `mixWithOthers` must *not* be set alongside it (`AudioContextIOS`'s own asserts refuse that combination; the category already implies it).
On Android it is configured to request no audio focus at all (`AndroidAudioFocus.none`), so a chime can never be the reason a call's audio pauses or ducks.

A single `AudioPlayer` instance handles every chime (`AudioPlayersSoundPlayer`), stopped and restarted on each `play()` call rather than pooled, since overlap is rare and briefly cutting one chime short for the next is not a defect worth the complexity of a pool.
Playback goes through a `SoundPlayer` seam so a test never touches a real audio device; see `notification_sound_message_test.dart`, `notification_sound_roster_test.dart` and `notification_sound_call_ring_test.dart` for the fakes.
The alone-in-a-call hold music (`hold_music_player.dart`) reuses the same package and the same no-audio-focus configuration.
It plays one of four bundled CC0 tracks (`assets/audio/music/`, credited in its `CREDITS.md`), as MP3 because `audioplayers` on Windows and iOS cannot decode OGG.
It goes to the device's own player and is never published to the room.
On iPhone it skips `audioplayers`, which resets the call's audio session, and plays through `HoldMusicChannel.swift`: an `AVAudioEngine` beside the call that reads the session's category and never sets it.
`audioplayers` has no output-device selection, so the music plays on the system default output rather than the speaker chosen in Voice settings.

### No charting package, for the Space analytics screen

The Space usage analytics screen (`docs/decisions/0008-space-analytics.md`) needed three small bar charts: messages by day, active hours, and a memory series.
`fl_chart` and `syncfusion_flutter_charts` were the two real candidates, and both were rejected on the same grounds this project already used for the Voice Canvas and the speaking ring: a small, bespoke drawing is a `CustomPainter`, not a dependency, and this is three bar charts, not a dashboard toolkit.
`fl_chart` alone would have pulled in real weight (its own gesture, tooltip, and legend machinery) for a screen with no gestures, no legend, and one visible series each.
`AnalyticsBarChart` (`client/packages/app/lib/src/widgets/analytics_bar_chart.dart`) is under 100 lines and is reused for all three series rather than growing a chart type per series.

### `window_manager`, `tray_manager` and `screen_retriever`, for the desktop window shell

`docs/decisions/0012-desktop-window-shell.md` designs the startup animation, close-to-tray and the frameless title bar; these three are what it recommends and why, restated here since a manifest comment is capped at two lines.

All three are published by `leanflutter.dev`, a verified pub.dev publisher, actively maintained, and none bundles a native capturer the way `flutter_soloud` did for the notification-sound slice - the shape this project's own screen-share segfault-on-Wayland trap came from and now checks for on every new native plugin.
Each wraps system APIs already linked into the app rather than compiling anything new in: GTK/GDK on Linux (`window_manager`), Win32 (both, once Windows is scaffolded), AppKit (both, once macOS is scaffolded), and `libayatana-appindicator3` for the Linux tray icon, which is why the Linux build-dependency lists in `main-builds.yml`, `client-ci.yml` and `release.yml` all gained `libayatana-appindicator3-dev` alongside this change.

`bitsdojo_window` was rejected: it solves the identical frameless/drag/resize problem `window_manager`'s own `setAsFrameless()`/`startDragging()` already solve, and this project already declines to carry two packages doing one job (one `AudioPlayer` instance rather than a pool, one bar-chart `CustomPainter` rather than a charting library, above).
`system_tray` was rejected too: an older, separately-authored `tray_manager` alternative with no reason to prefer it once `tray_manager` already shares a publisher and an idiom family with the window package this pass already chose.

Writing the window and tray plumbing from scratch was considered and rejected, on the inverse of the FFI-versus-system-library reasoning above: these three are not a bundled native capturer needing compiling, they are thin wrappers over real, already-linked system libraries, so reimplementing three platform-specific window backends plus a D-Bus tray protocol buys nothing a maintained package does not already give.
One piece stayed hand-written anyway: the Linux tray-availability probe (`linux/runner/linux_tray_probe_channel.cc`), a single `org.kde.StatusNotifierWatcher` D-Bus property read.
Pulling in a general-purpose Dart D-Bus package for one boolean is heavier than the job needs when GDBus is already linked into the app via GTK/GIO, and this project already has the identical precedent in this same directory: `clipboard_image_channel.cc`, a roughly-90-line hand-written channel bridging one narrow piece of GTK/glib functionality no package covers.

### `archive`, for bulk emoji import

Backlog #137 unzips an admin-picked `.zip` client-side and uploads one custom emoji per image inside it, one `POST /emoji` per file rather than a new server route: see `client/packages/app/lib/src/features/settings/screens/admin/emoji_bulk_plan.dart`.
`archive` is the standard pure-Dart zip codec (no FFI, no bundled native decoder), already present transitively through `image` (a `livekit_client` dependency), so this adds no new supply-chain surface, only a direct declaration of a package already in the resolved tree.

### `desktop_drop`, for OS drag-and-drop

Dragging a file onto the composer, or a `.zip` onto the emoji import card, reuses the exact same staging/upload paths the existing pickers already call - see `client/packages/app/lib/src/widgets/app_drop_zone.dart`.

`desktop_drop` (MixinNetwork) was picked over `super_drag_and_drop`: this feature only ever needs "which files landed on this widget", not `super_drag_and_drop`'s own virtual-file and clipboard-reading machinery, which this app has no other use for.
Its own `pubspec.yaml` declares plugin implementations for macOS, Linux, Windows, Android and web; there is no iOS entry, so `DropTarget` mounts everywhere but only ever receives events on the platforms that generate them.
Nothing here needs a `dart.library.*` conditional import: the package is a properly federated plugin (a real web implementation registered through the normal plugin registrant, not a `dart:io` shortcut), so `flutter build web --release` links it the same way it already links `file_picker`.
`app_drop_zone.dart` still gates the target on `kIsWeb` plus a desktop `defaultTargetPlatform`, never `Platform.isX`: a platform check here is about input capability, matching `docs/design/desktop-vs-mobile.md`'s own rule that a platform check is for capability, never for shape - OS drag-and-drop is meaningless on a touch screen regardless of which OS is under it.

### No plugin for the Android share target

slim-m is a destination in Android's share sheet (`ACTION_SEND` and `ACTION_SEND_MULTIPLE`), through `ShareIntakeChannel.kt` and `features/share/providers/share_source.dart`, a hand-written channel in the same shape as `ClipboardImageChannel.kt`.

Two plugins were checked rather than assumed.
`receive_sharing_intent` (kasem.dev, verified, 1.9.0) and `share_handler` (shoutsocial.com, verified, 0.0.25, last published about 15 months before this was written) both cover Android and iOS and nothing else.
Neither earns its place: the work here is Android only (an iOS share extension is a separate target with an app group, and is out of scope), so each would compile native code into builds where it does nothing, and a new Gradle dependency means new entries in `android/gradle/verification-metadata.xml` and a new thing for the Kotlin built-in migration to trip on.
What the feature needs is also small and wants control a plugin hides: copy each shared `content://` file into the app cache before answering, because the grant ends with the intent, and refuse `file://` URIs and the app's own provider, which a sender could use to name this app's private data.

Both plugins' setup notes also ask for `android:launchMode="singleTask"`, and that is the one manifest change that matters.
With the Flutter template's `singleTop` and an empty `taskAffinity`, a share from the system chooser started a second task with a second `MainActivity`, which is a second Flutter engine running the whole app beside the first, so the share launches `singleTask` and arrives in `onNewIntent` of the running one.

### `media_kit`, `media_kit_video` and `media_kit_libs_video`, for inline video playback

A `video/*` attachment used to render as an inert filename chip on every platform.
`video_player`, the Flutter-team package, was the obvious first candidate and is the wrong one for this project: its own platform list stops at Android, iOS, macOS and web, with no Linux or Windows support at all - the identical failure `just_audio` and `soundpool` had for the notification-sound slice above, and the same bar applies: Fedora KDE Plasma Wayland is where this client is validated day to day, not a release-only target.

`media_kit` covers all six shipped platforms, Linux and Windows included, and was checked rather than assumed: `flutter build linux --release` and a real widget test constructing its `Player` both ran clean on this project's own Fedora 44 development machine, against the system `mpv-libs` package already installed there (see below), which is the strongest evidence available short of a manual playback session.

Unlike `audioplayers` and `window_manager` above, this is not a thin wrapper over an already-linked system library on every platform - it is one on Linux specifically, and something else everywhere else. There are two separate paths to `libmpv`, not one, and conflating them is a trap this project's own CI hit directly: `media_kit`'s own Dart FFI layer (`native_library.dart`) resolves `libmpv` at runtime through `dart:ffi`'s `DynamicLibrary.open` to drive playback, exactly the dlopen shape this section originally described - but `media_kit_video`'s own Linux plugin (the video texture/rendering integration) does something different, and does it at build time: its `linux/CMakeLists.txt` runs `pkg_check_modules(mpv IMPORTED_TARGET mpv)` and `pkg_check_modules(epoxy IMPORTED_TARGET epoxy)`, then `target_link_libraries`s the plugin against both. `flutter build linux --release` on a plain GitHub-hosted Ubuntu runner failed on exactly this - `CMake Error ... Target "media_kit_video_plugin" links to: PkgConfig::mpv ... but the target was not found` - which a widget test on this project's own Fedora machine never caught, because that machine already has `mpv-devel` installed for unrelated reasons. Reproduced in a clean `ubuntu:24.04` container to confirm the fix: installing `libmpv-dev` and `libepoxy-dev` makes the CMake error disappear, and `readelf -d` on the resulting `libmedia_kit_video_plugin.so` shows real `NEEDED` entries for `libmpv.so.2` and `libepoxy.so.0` - not dlopen, a genuine link. `.github/actions/linux-build-deps` (the one shared composite action `client-ci.yml`, `main-builds.yml` and `release.yml` all use) now installs both.

That link has a second consequence beyond the build: Flutter's Linux embedder dlopens every registered plugin at process startup, not only when a video is actually opened, so a machine missing `libmpv.so.2` or `libepoxy.so.0` at runtime may fail to launch the app at all - not merely fail to play a video. `client-ci.yml`'s `linux desktop shell smoke` job downloads the compiled bundle and runs it under Xvfb, so it now installs the runtime packages (`libmpv2`, `libepoxy0`) alongside the other runtime libs it already named explicitly for the same reason (see that job's own comment on why the compile job's `-dev` packages do not carry over). On Android, iOS, macOS and Windows, `media_kit_libs_video` bundles a real prebuilt `libmpv` inside the plugin, the same shape `window_manager`'s wrappers use for their own platforms. On Linux, `media_kit_libs_linux` bundles nothing at all - a deliberate upstream choice ("this is how GNU/Linux works," its own README) - so both shared libraries have to already be on the machine, the same way GStreamer already has to be on the machine for `audioplayers_linux`. `packaging/rpm/slim-m-client.spec` now names the exact sonames (`libmpv.so.2` and `libepoxy.so.0`, not the unversioned `libmpv.so` the upstream docs quote, since a plain `mpv-libs` install - no `-devel` - only ships the versioned one, confirmed by installing it and checking) as explicit `Requires`, alongside the ones rpm's own ELF scan should already catch on its own now that they are real links rather than dlopen targets.

The Flatpak manifest (`packaging/flatpak/top.npcserver.slimm.yaml`) shipped this gap for a while: `org.freedesktop.Platform` carries no `libmpv`, and nothing built or vendored one the way `libayatana-appindicator3` already gets a module for the tray icon, so Flatpak installs of the client could not even launch. Closed by inspecting the runtime directly rather than assuming: `org.freedesktop.Platform//25.08` already carries `libepoxy.so.0` and the ffmpeg libraries (`libavcodec`/`libavformat`/`libavutil`/`libswscale`/`libswresample`) mpv links against, so neither is vendored. `libmpv` is genuinely absent, so a `libass` module and a `libplacebo`/`mpv` module pair now build it from source: `-Dcplayer=false -Dlibmpv=true` builds only the shared library mpv exposes to `media_kit_video`, not the CLI player. mpv has linked libplacebo unconditionally since 0.37, even for its plain GL output, not only its optional `vo_gpu_next` - avoiding that module by pinning mpv below 0.37 was rejected as a worse trade, since it means shipping a video-playback dependency more than two years stale for a shipping blocker fix. Both mpv and libplacebo build with Vulkan disabled (GL only), since `media_kit_video` only ever drives mpv's plain GL output and Vulkan support would add a second GPU API surface, and its own dependencies (`shaderc`, `glslang`), for no use. Built with `org.flatpak.Builder`, installed, and launched for real, twice, to isolate the fix from everything else on the build machine: the manifest without these modules reproduces the exact reported bug (`slim-m: error while loading shared libraries: libmpv.so.2: cannot open shared object file`), and the manifest with them gets straight past it, with `ldd` inside the installed sandbox confirming `libmpv.so.2`, `libepoxy.so.0`, `libass.so.9` and `libplacebo.so.360` all resolve. That run still didn't reach a window: it stopped on a separate, already-documented, unrelated defect in `packaging/flatpak/README.md` - a `GLIBC_2.43` symbol version the LiveKit Rust plugin picked up from being built on this machine's own newer glibc, not from anything media_kit touches - so a video attachment actually playing is still unconfirmed on this host. The rpm and the plain release tarball were already unaffected, since both rely on the distribution's own `mpv-libs`/`libepoxy` packages rather than the Flatpak sandbox's runtime.

The portable Linux tarball does not bundle `libmpv.so.2`, and this was decided rather than overlooked: a fresh Ubuntu 24.04 does not start `slimm_app` until `libmpv2` is installed, but Debian and Ubuntu build `libmpv2` under GPL-2+ (its `debian/copyright` lists `GPL-2+` alongside LGPL-2.1+) and it depends on roughly fifty packages including ffmpeg, which are GPL in the same builds. Shipping those next to a PolyForm Noncommercial client is not licence-clean, and an LGPL-only mpv/ffmpeg build would mean compiling and maintaining our own copies for every distribution. Instead the tarball ships a `slim-m` launcher (`packaging/linux/slim-m`) that runs `ldd` over the binary and every plugin, and prints the distro-specific package to install (`libmpv2` on Debian/Ubuntu and openSUSE, `mpv-libs` on Fedora, `mpv` on Arch) before exiting. Checked on the four test VMs against the released 0.87.0 tarball: Ubuntu 24.04 without `libmpv2` prints the message and, once installed, opens the window; openSUSE Tumbleweed and Arch report `libmpv.so.2` as their only missing library, and Fedora already has everything. `libjvm.so` shows as unresolved on every distribution because `libdartjni.so` links it, and is ignored since the app does not use the JVM bridge on Linux.

On every native platform libmpv never talks to a server itself.
`packages/app/lib/src/media_relay/local_media_relay.dart` listens on a loopback port under a random path and answers each of the player's range reads through the app's own HTTP client, so certificates, a private authority the system trusts, the direct route, proxies and token refresh work as they do for any other request, and the player holds no header.
The first read is made before the player is opened, so a file that cannot be loaded shows the usual error with Retry.
Reads are streamed with backpressure and nothing is written to disk by the relay.
`relay_player.dart` builds the player for it, and direct play from Jellyfin uses the same pair.
Connections made by libmpv itself were the alternative: the bundled builds use mbedTLS, which reads no system certificate store, so each platform would need an exported CA file, and private authorities with it.
A `Media` carries a name instead of the local address (`relay_address.dart`), and the player opens nothing but the file it is given: `access-references` and `ytdl` are off, so playlists and other files that only point elsewhere do not play.
On macOS the sandbox needs `com.apple.security.network.server` for the loopback listener.

The web backend is different again: `media_kit` embeds a plain HTML `<video>` element there rather than `libmpv`, and that element cannot carry the app's own bearer-token header the way a native network request can - see `attachment_video_source.dart`'s own doc comment for how each platform actually gets authenticated bytes to the player.

### `qr_flutter`, for the TOTP enrolment QR

The enrolment secret has to be scannable, or every member types 32 base32 characters by hand (decision 0048 keeps the text as well, because on a desktop the text is the normal path).

Chosen because it is the smallest thing that does the job: pure Dart painting over `qr`, no platform channel, no camera, no native build on any of the six targets, and BSD-3-Clause like most of this tree.
It only *draws* a code; nothing here reads one, so none of the camera-permission and platform-plugin weight of a scanner package comes with it.

### `local_auth`, for the biometric app lock

The owner's own ask ("Face ID login or finger print for devices without faceid") is really an app-lock feature, not a login: the server has no notion of a face or a fingerprint, so this can only ever gate access to a session slim-m already holds. `local_auth` is the Flutter team's own package for exactly that gate.

Constrained to `^3.0.1`, resolving to `3.0.2` at the time this landed; `3.x` was chosen over `2.x` for its simpler `authenticate`/`isDeviceSupported`/`LocalAuthException` surface.

Its own platform list is android, ios, macos and windows - there is no Linux implementation and no web implementation at all, so `supportsBiometricLock` in `biometric_auth_channel.dart` is what the settings toggle checks before the control is ever shown, matching the project's own "no dead control" rule for a platform gap like this (see `install_format.dart`'s treatment of desktop packaging for the same pattern).

License is BSD-3-Clause (the `flutter/packages` monorepo's own license), already on `deny.toml`'s allowlist, so no exception was needed.

### `flutter_timezone`, for the notification schedule's own device zone

The notification schedule (`docs/decisions/0033-notification-schedule.md`) needs the device's own IANA time zone name (`"America/New_York"`, not a raw UTC offset) so the server can evaluate the schedule correctly across a daylight-saving transition.

Flutter has no built-in way to ask the platform for this: `DateTime.now().timeZoneName` gives an abbreviation (`"PDT"`), not an IANA identifier, and there is no cross-platform API for the real one.
`flutter_timezone` (`tjarvstrand/flutter_timezone`, a maintained fork of the archived `flutter_native_timezone`, verified publisher on pub.dev) is a thin platform-channel wrapper reading the native zone: `TimeZone.getDefault().getID()` on Android, `NSTimeZone.local.identifier` on iOS/macOS, and the Linux/Windows equivalents.
Its own platform list covers Android, iOS, macOS, Windows, Linux and web, matching every platform this client ships to.

License is Apache-2.0, already on `deny.toml`'s allowlist.

### `share_plus` and `gal`, for sharing and saving an opened image

The image viewer's Share and Save controls (`fullscreen_image_actions.dart`, `image_export.dart`) need two system integrations: the OS share sheet, and the phone's photo library.
They are two packages because no single one does both, and each is only ever called on the platforms that have the thing it wraps.

`share_plus` (fluttercommunity.dev, verified publisher, BSD-3-Clause) wraps `UIActivityViewController` on iOS and `ACTION_SEND` on Android.
It also lists Linux, Windows and web, but there it degrades to a mailto or Web Share fallback rather than a real share sheet, so the viewer only shows the Share control on iOS and Android and never on a desktop window.
`super_clipboard` and `flutter_sharing_intent` were not looked at further: the first is a clipboard library and the second is about receiving shares.

`gal` (midoridesign.studio, MIT) writes bytes to the photo library on Android (SDK 21+), iOS 11+, macOS and Windows, using the platform's own media APIs with no bundled native library.
It has no Linux implementation, and this client does not call it off a phone anyway.
`image_gallery_saver` was rejected as unmaintained, and `saver_gallery` as a smaller fork doing the same job.
`file_picker` (already a dependency) cannot stand in for it: on iOS its `saveFile` is a Files export, not the photo library, and on Android it is the create-document flow.

Everywhere without a phone photo library, Save keeps using `file_picker`'s `saveFile`: a native Save as dialog on desktop and a download on web.
That is one existing dependency covering three platforms, so the two new packages only cover the two.

Permissions: iOS gets `NSPhotoLibraryAddUsageDescription` (write only, so no read prompt), and `hygiene.yml`'s purpose-string check now requires it.
Android gets `WRITE_EXTERNAL_STORAGE` capped at `maxSdkVersion="29"`, which `gal` documents as the only case needing it; Android 10 and later need none.
A refused permission surfaces as an `AppErrorState` naming Settings, never a silent no-op.
Neither iOS nor Android behavior has been run on a real device yet.

### `dbus`, for reading what a local player is playing

Rich presence (`docs/decisions/0044-rich-presence.md`) reads the current track from any MPRIS player on Linux, which means talking to the session bus.
`dbus` is the pure-Dart D-Bus client (`canonical/dbus.dart`), already in the tree as a transitive dependency at 0.7.14 and now a direct one of `slimm_platform`.
It is imported only through `now_playing.dart`'s conditional import, so a web build never compiles it, and only a Linux build ever opens a bus connection, and only while the person has switched sharing on.

License is BSD-3-Clause, already on `deny.toml`'s allowlist.

### `flutter_webrtc`, pinned to a fork for the Wayland screen picker

`flutter_webrtc` resolves from `github.com/Slim-m-org/flutter-webrtc` at a commit SHA, through `dependency_overrides` in `client/pubspec.yaml`.
The fork is upstream v1.6.2+hotfix.4 (libwebrtc m150) plus our desktop commits, rebased there in [0078](decisions/0078-flutter-webrtc-fork-on-1-6-2.md); the previous v1.6.0-based pin is tagged `slimm-pin-c4026c6` in the fork.
One adds a `resetDesktopSources` method, so a share on Linux/Wayland can open the portal picker again.
One opens the camera off the platform thread on Linux and Windows, where that thread also paints the window and takes input: a 4K webcam took about 3.8 s to open and froze the whole app for that long.
It also fixes the plugin's Linux and Windows task runners, which ran each task while holding their queue lock and hung if a task enqueued another.
Two make the video renderer cheaper: it creates its pixel buffer once, and converts a frame at the drawn size rather than the full frame.
The latest runs `getStats` off the platform thread too, since a stats poll during a camera open waited behind it for 1.5 to 1.9 s, and guards upstream's map of Unified Plan remote tracks with a lock, since it is written on the signaling thread and read on the platform thread.
It adds a microphone noise gate and level meter on the capture path, described in `docs/voice-input-gate.md`.
It also makes `getDisplayMedia` honour the width and height it is asked for: the desktop capturer has no size hook, so the published track reads the capture through a limiter that scales each frame down to fit, as described in `docs/research/screen-share-camera-real-encode-2026-11-02.md`.
The pinned commit is the `ref` in `client/pubspec.yaml`; `client/pubspec.lock` names it too, so both move together.
On Linux and Windows a closing connection waits for a statistics reading under way and answers the queued ones with an error, since reading a closed connection ended the app.
A track of an ended call is gone there, so `setVolume` answers that it cannot find it; `AudioTrackMissing` in `slimm_rtc` keeps that out of sight.
The Linux and Windows plugin also builds DeepFilterNet 3 (`third_party/dfn`, Rust through tract, MIT or Apache-2.0) with cargo for the Strongest noise suppression choice, so a desktop build needs a Rust toolchain or falls back to Strong; Cargo.lock pins it and about 28 MB (15 MB gzipped) is added to the plugin.
On Windows the share's source list is built on a worker thread, so a share can name one of the app's own windows, and the capturer's error is forwarded to Dart, so a closed shared window ends the share.
It also tells Dart when a shared screen pauses and resumes, such as when its monitor is unplugged, so the sharer can be told that viewers see a still picture.
The video renderer clears a stale track instead of keeping it, and follows tracks added to or removed from its stream.
On Windows an unpicked microphone opens the communications default device, and playback stays on the console default.
The audio session's ducking opt-out is what stops Windows turning every other app down during a call.
On Linux it lets the portal's chooser offer windows beside monitors, never reuses an earlier choice, and says which kind was picked; on X11 it lists windows with a picture each and reports a minimized shared window as a pause.
The share limiter holds back a frame with a side under 16 pixels, as it came or once fitted, because libwebrtc can round such a side to 0 and that ends the app on Windows and Linux alike; a minimized or hidden window sends a single pixel, from X11 and from the Windows capturer that asks the window to paint.
It is an override rather than a dependency of `slimm_rtc` because `livekit_client` requires `flutter_webrtc` from pub.dev, and pub refuses two sources for one package.
An override also ignores the version `livekit_client` asks for; 2.13.2 names `1.6.3`, while the fork is based on `1.6.2+hotfix.4` since 0078.
On Android the newest WebRTC build that any plugin names wins: 150.7871.10 from the fork, above the 150.7871.04 that `livekit_client` 2.13.2 names. iPhone and Mac use the build the fork names, 150.7871.10 as well.
`scripts/check-dart-licenses.py` reads the fork's LICENSE (MIT) from the pub cache's checkout, so it is classified like a hosted package.
Rebase steps are in `docs/research/linux-wayland-share-switch-2026-09-29/README.md`.

### `photo_manager`, for the phone composer's photo strip

The composer on a phone shows a strip of recent photos where the keyboard sits (`composer_photo_strip.dart`), instead of sending the user out to a system picker.
`file_picker` (already a dependency) cannot do this: it only opens the OS picker and returns the chosen file, and has no way to list the library or draw thumbnails in our own UI.
`photo_manager` (fluttercandies, Apache-2.0) is the maintained plugin that lists assets, renders thumbnails and reports the permission state, including the limited grant on iOS 14+ and Android 14+.
Its platform list is Android, iOS, macOS and OpenHarmony; it has no Linux, Windows or web implementation, so `photo_library_native.dart` is only reached through a `dart.library.io` conditional import and only builds a library on iOS and Android.
Everywhere else `photoLibraryProvider` is null and the Photos menu entry opens the system picker as before.

Permissions: iOS reuses the existing `NSPhotoLibraryUsageDescription` (checked by `hygiene.yml`'s purpose-string step), whose text already says the app opens the photo library to attach an image.
The strip is iOS only: no Android build declares a media permission, and every Android photo entry opens the system photo picker (see `image_picker` below).
A denied grant shows an inline panel with a button into the system picker, and a limited grant shows the allowed photos with an "Allow more" button that reopens the OS selection UI.

### `image_picker`, for "Take photo" and the Android photo picker

`avatar_camera_native.dart` calls `ImagePicker().pickImage(source: ImageSource.camera)` and hands the bytes to the existing crop and upload path.
It is reached through a `dart.library.io` conditional import and only builds a capture on iOS and Android; everywhere else `avatarCameraCaptureProvider` is null and the menu hides "Take photo".
It is used for the camera source only, because `photo_manager` above cannot capture.
Permissions: iOS reuses `NSCameraUsageDescription` (its text now also names profile photos) and Android reuses the `CAMERA` permission already declared for calls, so the two plugins add no new keys.
Real-camera capture on a phone is untested here and needs a device.

On Android, `system_photo_picker.dart` also uses it for the composer's Photo library and the avatar, banner and invite pickers, with `ImagePickerAndroid.useAndroidPhotoPicker` set so the system photo picker opens (newest first, multi-select, no media permission).
`file_picker`'s media filter opens the Documents browser there, which is why the two attach entries once showed two different galleries; iOS still uses `file_picker`'s `PHPicker`.
`image_picker_android` and `image_picker_platform_interface` are direct dependencies only to set that flag.

### `in_app_update`, for Play's flexible update

`self_update/play_update.dart` wraps it behind `PlayUpdatePort` so tests fake it; only a Play install ever calls it (decision 0025, phase 3).
It is MIT, from a verified publisher, Android only, and wraps Google's own Play Core `app-update` 2.1.0; 5.0.0 (July 2026) is the release that moved to Flutter's built-in Kotlin, which this app's Gradle setup needs.
It adds no permission, and `completeFlexibleUpdate` never resolves its future, so the app fires it without awaiting.
A real Play-side update is untested here: it needs the Play upload credential and a device installed from the internal track.

### The in-app YouTube player: `webview_flutter` on phones, hand-written hosts on desktop

Decision 0128 has the design; this records what each platform links and why the obvious plugins were turned down.
Every host plays YouTube's own embed player from `youtube-nocookie.com`, never a stream extracted with yt-dlp or mpv, which YouTube's terms forbid.

Phones use `webview_flutter` 4.14.1 with direct dependencies on `webview_flutter_android` 4.14.1 and `webview_flutter_wkwebview` 3.27.2, all three from the verified `flutter.dev` publisher under BSD-3-Clause.
They endorse android, ios and macos only, so nothing reaches the Linux or Windows builds.
The direct dependencies are for the settings the player needs: the app id as the page's base URL (YouTube refuses an embed with no referrer, errors 152 and 153), inline playback on iPhone, no user gesture on Android, and Android's fullscreen callbacks.
`webview_flutter_wkwebview` 3.27.2 needs Flutter 3.47.0, the version this repo pins; a downgrade below it breaks resolution.
Android gains `androidx.webkit` 1.15.0, recorded in `verification-metadata.xml`.

Linux has no pub package.
Every Linux webview plugin links its engine at build time: `webview_all_linux` and `webview_win_floating` link `webkit2gtk-4.1`, `desktop_webview_window` links WebKitGTK and libsoup, `flutter_inappwebview_linux` links WPE WebKit and fails to configure without it, and `webview_cef` downloads a 250 MB CEF build.
Flutter's Linux embedder loads every plugin at startup, so a NEEDED entry on WebKit would stop the app from starting wherever WebKit is missing, the same failure `media_kit_video`'s libmpv link caused in the flatpak.
Instead `linux/runner/webkit_loader.cc` opens `libwebkit2gtk-4.1.so.0` with `dlopen` and binds the handful of calls it uses, the same pattern as gtk-layer-shell in `screen_overlay.cc`.
It needs WebKitGTK 2.40 or newer and refuses to load when libsoup 2 is already in the process, since libsoup 2 and 3 abort when they meet.
The rpm carries `Recommends: webkit2gtk4.1`; the tarball and the flatpak run without it and open a video in the browser.
WebKitGTK is LGPL-2.1 and only loaded, never shipped.
The view is never shown: `linux/runner/youtube_player_channel.cc` copies its frames into a Flutter texture (decision 0128's 2026-11-20 amendment).

Windows has no pub package either.
`webview_windows` 0.4.0 was last released in 2024 on a 2022 WebView2 SDK, `flutter_inappwebview` 6.2 adds a Linux implementation that breaks every Linux build, and `webview_win_floating` and `webview_all` both link WebKitGTK on Linux too.
`windows/runner/youtube_player_win.cpp` hosts WebView2 directly, through a composition controller, and `youtube_player_capture.cpp` copies its visual into a Flutter texture with Windows.Graphics.Capture (the Windows SDK's C++/WinRT headers, `windowsapp`, `d3d11`, `dxgi` and `CoreMessaging`, all part of Windows).
`windows/runner/CMakeLists.txt` downloads the `Microsoft.Web.WebView2` 1.0.4314.35 nupkg (BSD-3-Clause, sha256 `90778deb1b77e36292828b4b5833c9255c27533f40e0ddd55891ae718944edc4`) at configure time and checks its hash, so no `nuget.exe` is needed.
Only its headers and `WebView2LoaderStatic.lib` are used, so no `WebView2Loader.dll` ships and the exe grows by about 0.2 MB.
The licenses gate does not see a CMake download, which is why it is recorded here.
The runtime is the system's Evergreen WebView2, part of Windows 11 and present on most Windows 10 machines; without it the player reports itself unavailable and a video opens in the browser.
The player's profile lives in `%LOCALAPPDATA%\slim-m\WebView2`, in private mode, and the installer removes it on uninstall.
A module's web app (decision 0149) uses the same SDK and runtime through `windows/runner/web_app_win.cpp`, a windowed controller in a child window rather than a captured texture; its profile is `%LOCALAPPDATA%\slim-m\WebView2App`, in private mode, because WebView2 refuses two environments on one folder with different options, and the installer removes it too.

`scripts/lib/test_webview_plugin_lock.py` fails if `pubspec.lock` ever gains one of the plugins above that would link a webview engine into the Linux build.

## Photo compression (jpeg-encoder, jpeg-decoder, fast_image_resize, zune-heic, oxipng)

The upload photo compressor (`media/compress`, decision record in `docs/research/media-compression.md`).
All are permissive-licensed.
`zune-heic` is the only HEIC decoder in the tree that is pure safe Rust and not AGPL.
`oxipng` is held to `default-features = false` (no CLI, no rayon, no zopfli) and pulls `libdeflater`, which builds with the C compiler the jemalloc build already needs.
`image` gains the `bmp` and `tiff` decoders for the same feature.

## psl

The sign-in portal (`crates/slimm-portal`) shows the address of a server with the part in bold that somebody had to register, `evil.example` in `chat.slim-m.space.evil.example`.
Which part that is only the Public Suffix List knows, and `psl` has it compiled in, so the portal asks nobody.
It decides nothing: with an old list the bold part of a very new suffix is off, and no address is let in or turned away by it.
MIT or Apache-2.0, no dependencies but its own `psl-types`, and only in the portal, never in the server.

## sodium (Dart)

libsodium for the keys of encrypted calls, used only by `client/packages/call_keys`, which the app does not depend on yet, so no released app contains it.
It needs `code_assets` 2, so `code_assets`, `objective_c`, `native_toolchain_c` and `archive` moved up in the shared lock file, and those do reach the app's builds.
Pinned exactly, because what seals and checks keys should change only on purpose.
Its build hook compiles the libsodium source that comes inside the package, so a build needs a C compiler and no download.
The reasons for libsodium are in docs/call-encryption.md, section 11.
