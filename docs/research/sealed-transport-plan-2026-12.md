# Sealed transport and encryption at rest

Date: 2026-12-02.
Status: final plan, scoped down on 2026-12-03 (section 9: Cloudflare is trusted, so phases 1 and 3 come first and phase 2 is deferred); written after 22 review rounds by six independent reviewers (adversarial, cryptography, server architecture, client, operations, performance); round 22 had no material issues from any of them. Resolutions for every round are in section 10. Section 9 lists the owner decisions this plan needs before work starts.
Owner's ask: "plan encryption work so our calls and chats and everything in between is safely communicated between client and server".
Owner's constraints (2026-12-02): the server must still read and use everything ("I'm the server, I have to decode the traffic anyway"), it ships as one switch for everyone, "nobody ever notices a difference throughout the entire app", and Cloudflare stays in front of the main hostname.

Background facts, with file paths, are in the research pass `encryption-research-2026-12-02.md` (section 1); the mobile call model is a separate plan, `mobile-calls-plan-2026-12-02.md`.

## 1. Goal and threat model

Content is readable at the two ends of each hop the deployment owns (the member's device and the slim-m server process) and nowhere in between.
Content means messages, attachments, call audio and video, transcripts, tokens and passwords.

| Adversary | Native apps | Web client | Calls |
| --- | --- | --- | --- |
| Passive Cloudflare, CDN, tunnel or proxy | protected (phase 2) | protected (phase 2) | protected (1c takes Cloudflare out of calls) |
| Passive member network (ISP, Wi-Fi) | protected (TLS today, still) | same | same |
| Active Cloudflare, or a network with its own trusted root CA (web column: one active contact can also leave planted code in the browser that keeps reading content and using the refresh key after the attacker leaves, until the member clears site data) | protected once the app has sealed with this server, for content no web session can read: anything a web member can read, and anything a web admin can see or do (reset codes, bots, webhooks, invites, and phase 4 call keys a web participant receives), is exposed to an active Cloudflare that serves altered web code; also except a member persuaded to type an attacker's fingerprint on the identity-change screen; the first contact is trust on first use unless an invite link minted by a native app was pasted into the app (3.2); a client whose pin has never been proven, or a first-ever contact, can be kept plain by an attacker present then (already trust on first use); a pin that has been proven cannot, because the marked identity proof below decides between plain and sealed; an active proxy can still delay a sealed request until the member's next sealed exchange from that context, or up to 12 hours if there is none (3.1) | not protected: whoever serves `/app` can serve altered code | not protected until phase 4 (signalling carries the DTLS fingerprints) |
| Other containers on bridge networks | protected once 1b moves every container Traefik routes for the slim-m hostnames off the shared network (server, LiveKit, listener, web client, site, beta and review) | same; until then the web is not protected, since a neighbour could answer for `/app` | same |
| Privileged, Docker-socket-mounting or host-network containers (on prod: `homeassistant`, `wings`, `gate`, the host-network bots, and the cs2-1v1 bot, which shares a network with a Docker socket proxy that allows creating containers) | not protected: they are equivalent to root or to the host's network namespace, can read `/data`, the data key and process memory, and can see the in-host hops that stay plaintext (Traefik to LiveKit signalling, server to listener audio and transcripts, the LiveKit API and webhook); 1b drops `NET_RAW` from every host-network container that stays and blocks host-netns access to the slim-m bridge addresses with an output-path rule, which narrows but does not remove this; moving or retiring those containers is the owner's call | same | same |
| Bots and `slimbots seal-proxy` | protected against passive observers; against active attackers only when `SLIMM_SERVER_FINGERPRINT` is set (2k), otherwise every restart is a first contact | n/a | n/a |
| Holder of a backup or bucket without the data key | protected for content once phase 3 ships and backups are encrypted (the backup never contains the key); copies made after 1e cannot impersonate the server because the seed is sealed (3.9); a copy made before 1e holds the raw seed and can impersonate the server to every pinned client for as long as the identity lasts, unless destroyed (the 1e purge step; rotating the identity instead is member-visible, section 9) | same | n/a |
| Holder of a data-volume snapshot | protected once the data key lives outside the data volume (1e moves prod's; an admin alert stays up on any install where it does not) | same | n/a |
| Holder of the host's whole disk | not protected unless the host disk is encrypted at rest, since the key file or override sits on it (OPERATING.md recommends full-disk encryption for this case) | same | n/a |
| The beta and review servers | protected once 1b gives them their own LiveKit instance; until then they hold prod's LiveKit secret and either could record any prod call | n/a | same |
| Recording now, server key stolen later | protected: session keys come only from ephemeral keys (3.1) | same | n/a |

May read content, by design: the slim-m server process and what it hands content to (the listener, modules, bots, push sealing), the operator, and the member's own devices.

Still visible to an observer after everything ships (push is covered by 3.10; on any install whose relay URL crosses a CDN, that CDN sees push metadata): that a device talks to the server, when and how much; the browser-navigated pages in 3.7; invite codes in links minted before phase 2 (old `/invite/{code}` form), and, to an active proxy, new-form codes opened in a browser, both of which grant membership; inbound webhook tokens, on every delivery, so Cloudflare can post as any webhook and rotating those tokens protects nothing; the host's IP.

Exact lengths: small messages, WebSocket frames and every authentication request are padded to buckets, and large bodies carry bounded padding (3.1), so lengths reveal a size class, not an exact size.

Plaintext attachments written before phase 3 stay recoverable from freed disk blocks and in backup snapshots until their normal retention lapses (3.8).

Credentials Cloudflare already saw in clear before the switch: any refresh token or web cookie current at the switch can be taken over by an active Cloudflare that recorded it, since a sealed rotation authenticates the server, not the client; the takeover lasts until the real device next refreshes, when reuse detection revokes the family and signs both out, so dormant devices are the exposure; passwords, TOTP secrets enrolled before the switch, admin-entered module and connector secrets, and earlier captured content are the same kind of residual; narrowing it (section 5 step 8) is an owner decision.

Out of scope: protecting members from their own server or operator (that is end-to-end encryption, which the owner rejected), a compromised member device, traffic analysis beyond the above.

## 2. Today

- Device to server: TLS terminated by Cloudflare in production; Cloudflare sees every request and WebSocket frame in clear.
- LiveKit signalling (`wss://livekit.npc-server.top`): also through Cloudflare (checked 2026-12-02).
- Call media: DTLS-SRTP, direct UDP to the host; the LiveKit process decrypts every packet.
- Push: sealed per device before it leaves the server.
- Inside the host: clear text between Traefik, server, LiveKit and listener, all on `traefik_proxy` with 48 other containers, none of which drop `NET_RAW` (checked 2026-12-02).
- The main server also publishes plain HTTP on `0.0.0.0:8095` for LAN clients and host-network bots.
- At rest: messages, transcripts, the search index and attachment blobs are plaintext in `/data`, the nightly backup and the Litestream bucket; TOTP and module secrets are sealed; the identity seed is stored raw; the data key sits in the same volume.
- Web sign-in: the refresh token is an HttpOnly `__Host-` cookie with `Path=/` (decision 0141), sent on every same-origin request.
- The origin IP is already public through the DNS-only `turn.npc-server.top`.

## 3. Design

### 3.1 Sealed sessions

Every request and WebSocket frame between an official client and the server is encrypted inside TLS under keys that only the server process and that client hold.

#### Handshake

A signed ephemeral key exchange, the same shape as TLS 1.3's CertificateVerify, with the pinned identity key as the only long-term key.

1. `POST /s/hello`: the client sends in clear a fresh X25519 public key, a 32-byte client nonce and the suites it accepts.
2. The server answers in clear with a fresh X25519 public key, a 32-byte server nonce, the chosen suite, the mode (`offered`, `required` or `off`) and an Ed25519 signature by the identity key (`identity.rs`) over `"slim-m handshake v1\n" || H(identity_pk || offered_suites || suite || client_eph_pk || client_nonce || server_eph_pk || server_nonce || mode)`.
   The transcript is SHA-256 over length-prefixed fields: fixed 32-byte keys and nonces, a u16 count and u16 ids for `offered_suites`, a u16 suite id and a one-byte mode; the same bytes feed `transcript_hash` (a vector checks that moving a byte between `offered_suites` and `suite` changes the hash).
   The reply is built by a minimal code path pinned by its own test, so a signed `off` can still be delivered when the rest of the sealed path is broken.
3. The client verifies the signature against the pinned identity; the signature is fresh for its own nonce, so neither the mode nor the reply can be replayed from another handshake.
4. Every implementation rejects a non-contributory (all-zero) DH result: the server checks `was_contributory()` and refuses the hello as `HelloFailure`, and clients add an explicit zero check where their library does not already refuse (an RFC 7748 low-order-point vector that Rust, Dart native and pure-Dart, the worker's JavaScript and Python all refuse).
   `prk = HKDF-Extract(salt = client_nonce || server_nonce, ikm = DH(client_eph, server_eph))`, then `HKDF-Expand(prk, "slim-m v1 " || label || transcript_hash)` for the labels `req`, `res`, `ws` and `id`; both ephemeral private keys are zeroized at once.

Properties: only the holder of the identity key can complete a handshake, everything is forward secret, and there is no other server key to store, rotate, publish or restore.
The suite field leaves room to add an ephemeral ML-KEM share (X-Wing) later without a protocol change.
The identity key signs exactly three formats, the existing v1 proof (`PROOF_CONTEXT`), the marked v2 proof (3.2) and the handshake, each with its own context string; a test checks that no input to one produces a valid signature in the other.
A replayed hello is harmless (the replayer cannot compute the DH) and costs the server what a fresh one does, so there is no replay set.
The seed is unsealed once at startup into a zeroizing `ed25519_dalek::SigningKey` held in `AppState` and used for both handshake and proof signatures, so a hello never queries the database (identity.rs's rule of never holding the key in memory is dropped: the data key and every session key are resident anyway).

Primitives on every client are X25519, HKDF-SHA256, Ed25519 verification and the AEAD, with no hand-written HPKE anywhere: `cryptography` 2.9.0 or `sodium` 4.x in Dart, WebCrypto (with `@noble/curves` 2.4.0 and `@noble/ciphers` 2.4.0 as the worker's fallback), and Python `cryptography` in `slimbots`.
Test vectors: RFC 7748, RFC 5869 and RFC 8439, plus Rust-generated session vectors that every implementation (Rust, Dart, the worker's JavaScript, Python) runs in CI.
Server crates: `ed25519-dalek` 2.2 (already present), plus new `x25519-dalek` 2.0.1 (sharing `curve25519-dalek` 4.1.3), `hkdf` 0.12.4 (matching the workspace `sha2` 0.10 and `hmac` 0.12), `chacha20poly1305` 0.10.1 and `aes-gcm` 0.10.3.
Binary HTTP (RFC 9292, indeterminate-length form for streamed bodies) is parsed in `sealed.rs` by a hand-written bounded parser rather than the `bhttp` crate, which allocates declared lengths: the inner head comes only from the first record's plaintext, every length prefix is checked against the bytes left in that record before allocating, field count and head size are capped at hyper's server limits (100 headers, the existing header byte limit), trailers are refused, and body chunks are read without per-length allocation; responses are framed by hand too; `bhttp` is used only to cross-check test vectors (2a/2i: a head declaring a 2^40-byte path, and one with 100k empty fields, each get a sealed 400 and the process stays up).

#### One nonce allocator per key

This is a hard rule in the 2a specification: every (key, nonce) pair is used once, and each key has exactly one place that allocates its nonces.

- Requests: one counter per session in one place (on native, the sealing isolate; on web, the page).
- Sealing on a socket is opt-in at the upgrade: the client offers the WebSocket subprotocol `slimm.sealed.v1`; without it the socket stays on today's text-hello path byte for byte, so existing bots and the loadtest's WebSocket client keep working on release N (test).
- A client with sticky sealing for this identity always takes the sealed socket path: it requires the selected protocol to be `slimm.sealed.v1` and the server's socket nonce as the first binary frame, never sends a text hello, and treats a 101 without the protocol or a text first frame as a connection error that retries (2e unit test; a 2j active scenario strips the protocol from both the request and the 101 and finds no ticket or event text on the wire).
- Each sealed socket derives its own keys: when the server selected the subprotocol, it sends a fresh 32-byte socket nonce in clear right after the upgrade and before reading or sealing anything; the client's first frame carries its own socket nonce and the sealed ticket under `HKDF(ws secret, client_sock_nonce || server_sock_nonce, "c2s")`, counter 0; the server's frames use the `"s2c"` key, counter 0.
  A reconnect inside one session therefore never repeats a nonce, and a replayed first frame yields different keys.
  Frames are binary; the first carries the session id in clear; the receiver always decrypts with nonce = the next expected counter, so a dropped, reordered or replayed frame fails to open and closes the socket, followed by the normal reconnect and resync; client-to-server frames are capped at 4 KiB of plaintext plus overhead and padding, a server-to-client frame is a sequence of records numbered from the socket counter, like request bodies, so events larger than 64 KiB (a `code_run.changed` carrying 64 KiB of output, a message with many embeds) still arrive live, never a silent socket close (2e: a full 64 KiB escaped-character code-run output over a sealed socket) (tests: a 4 KiB client frame passes sealed; a 4000-character multi-byte message event arrives over a sealed socket).
- Any second sealing context (the web download worker, a second browser tab, a desktop pop-out window's engine) runs its own `/s/hello`; raw keys never cross an isolate, worker or window boundary.
- A retry always takes a fresh counter.
- Tests: two sockets in one session, and a page plus worker issuing concurrent requests, never produce a repeated (key, nonce) on the wire.

#### Requests and bodies

- `POST /s` carries the session id in clear and a body of records of at most 64 KiB holding a Binary HTTP inner request; record nonce = 64-bit request counter || 24-bit record index || 8-bit final flag, session id as additional data; responses use the response key and the same layout.
- The decrypting inner body yields an empty data frame whenever outer ciphertext bytes arrive (and 2b changes the bandwidth test's `ReceiptTiming::record` to ignore zero-length chunks, which it does not today, so its first-chunk exclusion stays correct; unit test: an empty frame then two real chunks leaves the first real chunk out of the timed bytes), so the inner per-frame body timeout (15 s) sees progress on slow links exactly as it does today (2i: a sealed upload paced at 3 KB/s completes).
- Record index k+1 must follow record k within a body; a skipped or repeated index is an error.
- Padding, measured on the body length: 256-byte steps below 4 KiB and Padme above that (at most about 12% overhead everywhere), with a streamed body's padding carried in padding-only records before the final-flagged one, counted in the record-index sequence (a 2a vector for a 16 MiB body whose Padme pad exceeds one record, run against all four implementations); mandatory on every WebSocket frame and on the authentication routes (sign-in, password change, TOTP, reset code, refresh).
  2a vectors and 2j assertions: sign-ins with 8- and 20-character passwords have the same outer length; a 16 MiB upload part and a 100 MB download cost at most about 12% more bytes on the wire than their plaintext; the cost gates measure bytes on the wire.
- The decrypting body returns an error, never a clean end, when the stream ends without a final-flagged record or continues after one, and it enforces the inner `Content-Length` as hyper does; a truncated upload leaves no attachment row or blob (test).
- Replay: a 1024-wide sliding window of request counters per session; the server reserves a counter with an atomic check-and-set under the session lock when the first record opens, before dispatch, and never releases it, so a failed or truncated request burns its counter and the server seals at most one response per counter (test: two concurrent copies of one sealed request on separate connections; exactly one dispatches, the other is refused before any response record is sealed).
  As defence in depth each response's key is derived from the response secret plus 16 fresh server-random bytes sent in clear at the start of the response body, and likewise each request body starts with 16 fresh client-random bytes in clear and is sealed under `HKDF(req secret, salt, "req")`, with the counter kept in the nonce and the replay window exactly as above; a client counter bug is then not catastrophic and each AES-GCM key covers one body (2a vectors include the salted request key).
  The client assigns counters in its network stack's send order, so its own bursts do not fall out of the window (test: 2000 concurrent small requests); a counter that is nonetheless below the window gets a refusal sealed under a salted response key once the first record has opened, and the client resends it under a fresh counter only by the same rule as the `409` below (a replayed or forged refusal could otherwise run a request twice); an unsealed refusal to a sticky client is a connection error (2i test: a proxy executes a sealed POST, holds the exchange, replays it after 1024 newer counters, delivers the refusal; the server executes the POST once).
  No timestamps anywhere, so clock skew cannot cause a refusal.
  Held delivery: using the one-second bucket ring below, the server refuses counter c (with the sealed refusal, under the resend rules) when any higher counter of that session was opened more than 60 seconds ago; counters follow send order, so this proves c was held without trusting any clock.
  The rule applies only to requests whose whole inner request fits in the first record (final flag on record 0): proxies such as Cloudflare and nginx buffer large bodies before forwarding them, so a multi-record body (upload parts and other large bodies, which are offset-keyed or deduplicated) arrives late for honest reasons and is exempt; a proxy holding a large body is a stated residual (2i/2j: a sealed 16 MiB part paced past 90 s through nginx with default buffering, while small sealed requests keep flowing, completes; the same check runs through Cloudflare on prod before step 4).
  After any sealed request that gets no sealed response (a timeout or connection error), the client re-handshakes before its next request, and once no request sealed under the earlier session is still outstanding, a bound request of the new session names the earlier session ids from the same context, which the server retires (2i: a held PUT released after a later PUT is refused; a request on the old session id is refused once the client has rebound).
- The outer route's own limits (header size, a concurrency cap and a read timeout) cover only reading and opening the first record, which holds the inner head; the slot is released at dispatch, and from then on the inner per-class caps and timeouts govern, so long downloads never block other calls.

#### Sessions

- `/s/hello` has its own rate limiter with its own bounded bucket map, outside the shared limiter map and its fail-closed anonymous ceiling (issue 2068), so a flood on any other class cannot block members re-handshaking; at its own ceiling it fails open under a global hello CPU budget (a hello costs about 150 microseconds and no Argon2).
  Per resolved address it allows a burst of 64 and several per second, plus a post-start allowance for the first few minutes after a restart sized to the devices bound before it, so a whole community behind one address reconnects after a deploy; malformed hellos charge `HelloFailure`.
  The existing `proxy_hint` warning about misconfigured trusted proxies becomes an admin alert before `offered` is a self-host default.
- An unbound session entry has a fixed budget of a few hundred bytes (keys, ids, expiry); the replay window and held-delivery bookkeeping are allocated only when the first request record opens, as a 1024-bit bitmap plus a ring of 60 one-second buckets each holding the highest counter opened in that second (about 0.5 KiB per bound session; the hold check takes the maximum over buckets older than 60 seconds); the herd gate's RSS bound is pool capacity times entry size, measured on the musl image while a flood completes hellos and sends one request on each.
- A new session lands in an "unbound" pool with a 2-minute expiry, sized to at least the global hello budget rate times a 10-second bind window; when it is full its oldest unbound entry is evicted, and a new hello is never refused (herd-gate case: a real hello completes and binds while a flood at the full budget runs from many /64s).
- A successful download-capability redemption binds a session too (to the capability's device), so the download worker's session leaves the unbound pool.
- `Authed` records the device id into a slot carried by the `Sealed` extension, and `sealed.rs` binds the session from it on the first authenticated request after the hello; a later request with a different device's token (a sign-out and sign-in as another account) is refused inside `Authed`, which compares against the session's bound device through a handle on the `Sealed` extension before the handler runs, with an internal marker that `sealed.rs` turns into the outer `409`; the client also starts a fresh handshake whenever it signs in on an origin, so this path is only a safety net.
  Bound sessions are capped per device, sized above the documented context count (tabs, the download worker, pop-outs); at the cap, binding a new session evicts that device's least-recently-used bound session, which is safe because only the device's own token holder can bind, and the first bound request may name the session it replaces so the server retires it at once (2i/2j: one device re-handshakes 100 times in an hour and every new session binds and works); bound sessions are also capped in total, idle-expire after 12 hours, live at most 24 hours (then re-handshake silently), and are never evicted by unbound pressure.
- Lost-session signal, decided before dispatch and distinct from every inner status; `sealed.rs` drains the outer body up to a few MiB or a short timeout before answering, so the client can read it; past that, a sealed streamed request that ends in a connection reset or an unsealed 5xx re-handshakes before its next attempt (the mid-upload restart test runs on the LAN direct route and through a TLS proxy, not only loopback): `409` with a `sealed-session-unknown` marker in the outer body.
  Not `421`, which browsers retry on their own over a new connection, resending the whole body.
  The session id and the marker travel in outer bodies, so no new header needs CORS changes for cross-origin web clients (tested with a CORS policy set).
- Recovery: the `409` is an unauthenticated outer status that an active proxy can forge after letting a request execute, so after a re-handshake the sealing client resends only requests whose inner method is in today's replayable set (`GET`, `HEAD`, `PUT`, `DELETE`, `_replayable` in `client_transport.dart`) or that the caller explicitly flags as deduplicated by the server (only call sites whose routes dedupe on an id in the body: message send, canvas ops and placements; never a header); anything else surfaces as a connection error, exactly as a dropped POST does today (2i test: a proxy forwards a sealed POST, drops the response, injects a `409`; the server executes it once).
  Buffered and small replayable bodies are resent inside the sealing client; one-shot streamed bodies return a typed `SealedSessionLost` to their caller, and `sendStreamed` and the diagnostics callers reopen the body through `open()` without refreshing the access token (test: restart the server mid-upload; the upload finishes and no refresh token rotates).
- The hello reply carries the unbound and bound idle expiries and the session's absolute expiry; a few minutes before that cap the sealing client re-handshakes in the background and moves new requests to the new session, retiring the old one through the "names the earlier session" mechanism, and at the cap the server closes that session's sealed sockets normally so the WebSocket-drop signal fires too (2i/2j: with the cap shortened and the WebSocket alive, a non-replayable POST just after the cap completes with no error state); WebSocket frames refresh the session's idle timer; and before a request it would not be allowed to resend, the sealing client re-handshakes first if the WebSocket has dropped since the last successful sealed exchange (the deploy signal) or the session is near its unbound or idle expiry by its own clock; `POST /auth/ws-ticket` and the voice heartbeat are flagged resendable (2d/2i: wait 3 minutes at the TOTP step and at the join form and finish without a connection error; restart the server, then edit a message before the sync reconnects, with no error state).
- A cold start is one hello round trip; a lost session costs one failed request plus the hello (2j checks on Chrome and Firefox that the body is sent once).

#### Rebuilding the inner request on the server

- `/s` and `/s/hello` are `.route` calls in `src/http/sealed.rs` on a thin outer router whose fallback is the application, so the OpenAPI contract scanner sees them and they get their own trace span and panic guard.
- Every sealed outer response is `200` with `Content-Type: application/slimm-sealed`; its only outer headers are the server's fixed set plus the 3.3 cookie clears; inner status and headers, `Retry-After` included, exist only inside the Binary HTTP response, and the only outer `Retry-After` is the hello class's own `429` (2i: a failed and a successful sealed sign-in produce the same outer status and header set).
- The application router is built once and `/s` dispatches to a clone of that same instance, so in-flight caps and route timings are shared between plain and sealed requests (test).
- The router, `lib.rs`'s `Extension` layers, sealing and CORS move into one library function that `lib.rs` and the test support both call, so integration tests exercise the real stack.
- The sealed response body wrapper and the outer-body drain run each `poll_frame` under the request mark and `catch_unwind`, so a panic while streaming ends that one response with a body error instead of aborting the process (extending the `panic_guard_contained` test with a sealed body that panics mid-stream).
- `/s` and `/s/hello` require `Content-Type: application/slimm-sealed`, which is not CORS-safelisted, so a cross-origin sender needs a preflight; `sealed.rs` copies the outer `Cookie` (for the 3.3 migration only) only when `Sec-Fetch-Site` is `same-origin` or absent (2h: a no-cors POST to `/s` from a sibling origin carrying the cookie does not rotate or clear it).
- The inner request copies exactly two extensions from the outer one, `ConnectInfo<SocketAddr>` and a new `Sealed { session }`, and nothing else (no `MatchedPath`, `OriginalUri` or `OnUpgrade`), then goes through the same layers, so connector gating, the admin audit log, request tracing and route timing see the real inner path.
- It strips from the inner headers `Host`, `Cookie`, `Connection`, `Upgrade`, `TE`, `Transfer-Encoding`, `X-Forwarded-*`, `Forwarded`, `X-Real-IP` and `CF-Connecting-IP`, and copies `Host`, the forwarding headers and (only for the one-time migration in 3.3) `Cookie` from the outer request; an inner `/ws` or `/s` is refused.
- Tests: a sealed sign-in with a forged inner `X-Forwarded-For` is throttled under the outer address; a connector token through `/s` gets the same gate verdict as plain; an audited admin route through `/s` writes an audit row; a handler that reads a `lib.rs` extension works through `/s`.

#### Compression

- Sealed responses are not compressed.
  Any response that holds other members' content can be written into by an observer (an inbound webhook, whose token Cloudflare sees on every delivery, an old-form invite, an unsealed bot), so compressed length would be an oracle on message text.
- Wire size is a phase 2 exit gate, not a report: history pages, initial sync and member lists, and the cold-start gate (first message list on a web reload and on a phone resumed after an hour), measured under a named throttled mobile profile (1.6 Mbps down, 150 ms round trip) against today's Cloudflare-compressed baseline.
  If it fails, responses are compressed with zstd using a fixed preset dictionary built only from the API's field names and structural JSON (no member content, so it carries nothing an observer could inject against), which recovers most of the cross-message redundancy without one message sharing a context with another's content; the decoder is named per platform (a pinned WASM zstd decoder with dictionary support on the web, libzstd over FFI or the platform library on native), joins the 2c packaging spike, and its decode time per history page on the low-end phone browser is part of the cold-start gate; anything still over budget is an owner decision before rollout.

#### Cost

Measured on the dev box with `cryptography` 2.9.0: pure Dart ChaCha20-Poly1305 47 to 65 MB/s, Dart AES-GCM 19 MB/s, WebCrypto AES-GCM about 1.7 GB/s; the LAN direct route moves 116 MB/s.

- The server offers AES-256-GCM and ChaCha20-Poly1305 and sets its preference at startup from a CPU feature check: without AES hardware (an arm64 board without the crypto extensions, such as a Raspberry Pi 4) it prefers ChaCha20-Poly1305 for native clients and still accepts AES-GCM from web clients; OPERATING.md states the expected rate on such hosts.
  The pinned crates use aarch64 hardware only under compile-time flags, so the server build sets `--cfg aes_armv8 --cfg polyval_armv8 --cfg chacha20_force_neon` for aarch64 in one place (target-scoped rustflags), a startup self-test logs the AEAD backend actually compiled in, and the suite preference uses what is compiled plus what the CPU offers; an arm64 row joins the gates (sealed LAN download, per-delivery CPU and the 3a sweep rate on a Pi-class board).
- Web, secure context: AES-256-GCM, X25519, Ed25519 verification and HKDF through WebCrypto, with pure Dart only as the fallback; main-thread handshake time on a low-end phone browser is part of the cold-start gate; where WebCrypto X25519 is missing (older browsers and webviews), pure-Dart X25519 for the one operation per handshake, keeping WebCrypto AES-GCM; the download worker uses a small JavaScript X25519 there; an old-browser row is in the 2j matrix.
- Web over plain http on a local address (no WebCrypto there): no sealing, and it is unsupported under `required`; LAN web users need https there.
- Native: handshake signatures are verified with libsodium `crypto_sign_verify_detached` in the sealing isolate; one long-lived sealing isolate started with `Isolate.spawn` for the life of the app, with libsodium from the `sodium` package (which bundles libsodium 1.0.22 and compiles it through Dart build hooks; pinned to 4.1.2+1 until the toolchain reaches Dart 3.14, then 4.1.5+), initialized with `SodiumSumoInit.init()` inside its `Isolate.spawn` entry point (`SodiumSumoInit` for X25519, `kdfHkdfSha256`, and the raw `LibSodiumFFI` bindings for `crypto_aead_aes256gcm_*` and `crypto_aead_chacha20poly1305_ietf_*`; never the high-level `aeadChaCha20Poly1305` getter, which is the 64-bit-nonce construction).
  AES-256-GCM only where `crypto_aead_aes256gcm_is_available()`, ChaCha20-Poly1305-IETF otherwise.
  Key generation, the key schedule and every nonce counter live only in that isolate; the UI isolate hands it plaintext as `TransferableTypedData` and never holds keys.
  Flow control across the isolate hop: each stream has a bounded number of ciphertext records in flight (4 to 8, at most about 512 KiB); the UI isolate pauses the outer response subscription until the sealing isolate returns a credit after delivering a record's plaintext to its consumer; plaintext returned to the UI isolate is credited only once the consumer's stream has taken it, so pausing a `Stream` still reaches the socket; the loopback proxy issues bounded sealed range fetches (1 to 4 MiB) only as the player consumes them (gates: on the mid-range Android phone and the pure-Dart fallback, a 4 GB native download over the LAN direct route, and a long attachment video paused 5 minutes after start and after a seek, each keep app RSS under 64 MiB above baseline).
  Network I/O stays where it is: every socket remains in the UI isolate's `IoDirectRoute` stack (direct-route choice, backoff, proxy lookup, the decision 0056 root fetching, the bearer token and its refresh) and carries only ciphertext; the sealing isolate does crypto only and yields to its event loop after each record, so small requests and frames interleave with large bodies; a test asserts one session never spawns a second isolate, and one record's AEAD output matches the Rust crates.
  A packaging spike first proves it builds in every release path (Flatpak offline build, COPR, Windows, Android aab, iOS TestFlight); the spike checks the build hook compiles the bundled libsodium with no network access in the Flatpak offline build, in COPR mock, on Windows (MSVC), for the Android NDK and for iOS; vendoring libsodium is the fallback.
  A client whose AEAD is not backed by hardware, libsodium, a platform AEAD or WebCrypto (the pure-Dart fallback) offers only ChaCha20-Poly1305, since pure-Dart AES-GCM is slow and not constant time (2c test on the offered-suite list per backend).
  Fallback if it does not: `cryptography_flutter` platform AEADs on Android, iOS and macOS, and on Linux and Windows the pure Dart AEAD opening records in parallel on a small pool of decrypt-only isolates (records are independent; nonces are still allocated in the one sealing isolate); the 90 MB/s gate applies to whichever path ships, measured also on the lowest supported Windows machine.
- Gates before any rollout step (section 5): sealed LAN download at 90 MB/s or more on Linux; no dropped frames while a 100 MB attachment downloads, and while a high-bitrate attachment video plays and is seeked 10 times, on a mid-range Android phone and on mobile Safari; p95 of a small authenticated GET and WebSocket frame delay stay within budget while a 64 MiB upload and a 100 MB download run, on that phone and on the fallback path; added p95 per-request latency under 5 ms on those devices; time to the first message list on a web reload and on a phone resumed after an hour idle within today's plus one round trip through Cloudflare; a deploy-herd loadtest (every `scripts/loadtest.py --users 100 --senders 50` user re-handshaking at once through a Python sealing client reusing the 2k code, arriving from many distinct forwarded addresses through a trusted-proxy hop, plus a case of 30 contexts from one address all finishing the hello within a second, a case of the whole community from one address, and a case with the shared limiter map filled by anonymous keys on another class, with server RSS bounded under a sustained hello flood) and per-delivery CPU and RSS on the shipped static musl binary within 10% of plain.

### 3.2 Trusting the right key, and never falling back

- Sticky sealing: when a signed handshake completes with mode `offered` or `required`, the client records "this identity seals" next to the identity pin.
  From then on, for that server, only a sealed response can yield application data or an authentication decision; any unsealed outer status is a connection error that retries; a failed hello is a connection error, never a reason to go plain.
- The only way back to plain is a handshake signed with mode `off` (the operator's `SLIMM_SEALED=off`), which is fresh for the client's nonce and cannot be replayed.
  The identity-change screen's "Trust the new server" action never clears sticky sealing.
- Identity changes for proven and sealed pins: for a proven pin, today's `acceptMissingIdentity` carry-on is removed, so a missing identity or failed proof is a connection error that retries, never plain; for a sticky pin, the identity is decided by the signed hello, never by plain `/version`, and a hello whose signature does not verify against the pin is a connection error, not a prompt to re-pin from a value the network supplied.
  There is no silent identity rotation, and a pasted link never re-pins: a pasted invite whose `fp` differs from an existing pin for that origin is refused with a warning while the pinned key still verifies a hello (anyone can write a link, and an active Cloudflare can post one through a webhook).
  A sealed identity changes only from the identity-mismatch error state, through a dedicated screen that says the new fingerprint must come from the operator directly and never from a message in the app; the member types or pastes the full 64-hex fingerprint (printed by the host CLI), never the 55-bit five words, and the screen states that this replaces the server's identity (an owner decision, section 9; legitimate changes are rare, such as a server rebuilt without its key); the everyday five-words display is unchanged.
  What remains is social engineering: a member persuaded to type an attacker's fingerprint on that screen (stated in section 1).
  2i/2j: with a sticky pin, a proxy presents its own key and the member pastes an invite carrying that key's `fp`; the result is a refusal, not a re-pin, and no bearer reaches the proxy.
  2i/2j: a proxy strips the identity from `/version` and fails the proof, the member taps through, and still no bearer is sent plain; a proxy presents its own key to a sealed pin and the app shows a connection error, not the trust prompt.
- A fingerprint from a pasted invite makes the identity mandatory and the mode provable from the very first request: plain is accepted only after a signed hello in mode `off` or a v1 signature over a marked challenge (a pre-N server), both verified against `fp`; a v2 `offered` or `required` answer means sealed, and no valid proof of the `fp` key is a connection error, never plain; native clients add `fp` to links they mint only when their pin is proven, so links never point a joiner at a server too old to prove its identity (2d/2i: pasted-`fp` joins against a pre-N server and against a server in `off` succeed in plain; the same joins through a proxy that 404s `/s/hello` against a server N in `offered` fail with a connection error and send no bearer).
- Rollback: release N adds a migration, so an older binary refuses to start on its database and a rollback below N is structurally impossible; OPERATING.md says to set `off` first and keep it until every device that has sealed has since completed a signed-`off` handshake (the step 5 admin view counts devices whose last handshake was sealed); devices not opened during that window must clear app data or reinstall after a downgrade below N, which the runbook says plainly.
- First contact: invite links are minted as `/invite#c=<code>&fp=<fingerprint>`, so neither the code nor the full SHA-256 fingerprint of the identity key ever reaches the network.
  Only native clients put `fp` in links they mint, from their own pin; the web client, whose code an active proxy controls, mints the fragment form without `fp` (test: the web build never emits `fp`), and a native app treats an `fp`-less paste as trust on first use.
  The `/invite` landing page is a static page whose single inline script moves the fragment into `/app/#/join?c=..&fp=..`; it sends a CSP of `script-src 'sha256-<hash of that script>'` with no `'unsafe-inline'` and no `'self'`, so the script Cloudflare injects into HTML on the main hostname (JS Detections) cannot run, and its first statement copies the fragment into a local variable and clears it from the URL before the async web probe (2g/2j against prod through Cloudflare before step 4: the CSP blocks the injected script and no request carries the code; 1b records that the CSP is what keeps that script out of `/app` and `/invite`, or turns JS Detections off for the slim-m hostnames); the Flutter web client renders the preview (name, member count, icon) through its sealed client, so the page needs no crypto of its own.
  The fragment form is minted only for a server that has completed a signed `/s/hello` with this client (in any mode, which proves it is N or later and cannot be stripped like a `/version` field); any other server keeps getting the old `/invite/{code}` form.
  The static `/invite` page always renders the `slimm://join?server=..&code=..` handoff (old parameter names, so pre-N+1 apps can join) and "Get the app", and offers or redirects to `/app/#/join` only after the existing web probe finds `/app/version.json` (2g: a fragment link on a self-host without the web profile still reaches the app; an N+1 client signed in to a pre-N server mints a link that opens).
  `buildInviteLink` switches to the fragment form under that rule; `parseInviteLink`, `parseInviteQuery`, deep links and the web join route accept `c` and `fp` and carry the fingerprint into the mandatory-identity rule below; old `/invite/{code}` links keep parsing and working and are listed in section 1 as leaking the code.
  Link unfurlers in other chat apps lose the space name on new invite links (owner decision, section 9).
  The app reads it only from a link pasted into it (desktop paste-to-join and a paste field on the phone join screen), never from the `slimm://` handoff the page renders, which an active proxy could rewrite.
  Universal or App Links are an optional extra only for hostnames baked into official builds.
  Any other first contact, and every web first contact, is trust on first use.
- Marked identity proof (decides plain or sealed for a proven pin): client N+1 sends `/identity/proof` a challenge in a fixed marked format (fixed length, fixed prefix inside the random bytes); server N answers a marked challenge only under a new context, `"slim-m identity proof v2\n" || challenge || mode`, and answers unmarked challenges in v1 as today, so older clients are unaffected.
  For a server whose `server_identity_proved` flag is set, client N+1 sends no credential-bearing plain request until either a signed `/s/hello` completes (in any mode, `off` included, which settles it with no proof call) or, when the hello fails, a proof verifies; the gate runs once per launch per address and again only after a hello failure, and marked proof challenges use the hello limiter class (its own map, failing open under the hello budget) rather than the shared read limit (herd case: with the shared map filled and the server in `off`, a whole community behind one address relaunches and every member sends a message within the cold-start budget): a v1 signature over the marked challenge means a pre-N server, so plain is fine; a v2 signature with `off` means plain is fine; a v2 signature with `offered` or `required` records sticky sealing and requires `/s/hello`; an unanswered, busy or 404 proof from a proven server is a connection error that retries, never plain (unlike today's fail-open recheck).
  The proof context joins the cross-format signing test (three formats: v1 proof, v2 proof, handshake); 2i/2j: a proxy 404s `/s/hello` and drops `/identity/proof` for a previously proven pin, and no bearer appears on the wire.
- A web client without a secure context (`window.isSecureContext` false or no `crypto.subtle`, a LAN plain-http origin) never sends `/s/hello` and never records sticky sealing: it treats `offered` like `off` and continues in plain, and `required` or a `426 sealing-required` shows the existing unsupported state with a line saying https is needed, not a retry loop (2d/2j: such a client with a proven pin keeps working under `offered` after a reload).
- Transition: what remains is first-ever contacts and pins that have never been proven, which are trust on first use anyway; an active attacker present then can keep such a member plain, and the step 5 plain-traffic count cannot see an edge that relays plain members through its own sealed session.
  No client release closes this by refusing plain in general: that would lock members out of every self-host that has not upgraded and of any server using the kill switch.
  A server that has never sealed with this client stays usable in plain; a signed `off` handshake stays a valid way back to plain in every release.
- Broken-handshake recovery: `main-builds` runs an end-to-end handshake (a sealed sign-in and one sealed WebSocket frame) against the built server image before it pushes `latest`; `web-latest` is gated on a headless-browser smoke against the just-built server and web images (sealed sign-in, one sealed WebSocket frame, one download-worker range fetch, and the 2j recording proxy finding no plaintext token), which is also a required check on PRs touching the sealing code or the service worker; the same handshake smoke runs before COPR and TestFlight snapshots move.
  OPERATING.md has a runbook: for a server-side break, the minimal signed-`off` path in 3.1, then a forward fix; for a web-side break, pin the web client service to the previous `sha-` tag (the web image has no migration floor, and sticky state survives a rollback to an earlier sealing build).
- The web client's code is served through Cloudflare, so the web is protected against passive observers only.

### 3.3 Web sign-in without a cookie Cloudflare can see

Decision 0141's HttpOnly cookie rides on every same-origin request, including `POST /s`, so it would keep reaching Cloudflare.
New rule, superseding 0141's storage choice (owner sign-off, section 9):

- The web transport becomes its own fetch-based client; same-origin sealed calls and the hello use `credentials: 'same-origin'`, so they share the page's HTTP/2 connection (a credentials-omitted request cannot reuse it, which would cost a second connection on every cold load), and once migrated nothing rides along because the cookies are cleared and never set again for a bound account; `omit` is kept only for cross-origin servers (2h counts connections as well as round trips on a cold reload: no second HTTP connection to the origin besides the WebSocket); uploads keep `XMLHttpRequest` for progress, sending a sealed body to `/s` (once the cookies are cleared, nothing rides along).
- At sign-in the web client creates a non-extractable WebCrypto P-256 key in IndexedDB and registers its public half inside the sealed request; the refresh token travels only inside sealed bodies and is kept in IndexedDB.
  A refresh-driven re-handshake on the web is used only for the refresh and never retires or evicts the session carrying a live sealed WebSocket, which only the 24-hour cap closes (2h: a tab open for 2 hours keeps one WebSocket connection through 8 refreshes).
  `/auth/refresh` also requires a P-256 signature (server `p256` 0.13.2 with `ecdsa`, verifying WebCrypto's 64-byte P1363 encoding, with a WebCrypto-generated vector in 2a) over `"slim-m refresh proof v1\n" || transcript_hash || u64 counter || SHA-256(body)`, accepted only within 2 minutes of the session's hello (a later refresh re-handshakes first, which costs a cold load nothing extra); the transcript hash is fresh per hello, since it includes the server nonce, and the proof is accepted once through the counter reservation; proofs therefore cannot be made ahead of time, and a cold web load costs hello, refresh, call: one round trip more than today (2h counts the round trips on a reload).
  What remains: an XSS can refresh while it is running in the page, but cannot take a credential away that works after it is gone; the token alone, wherever it leaks, cannot refresh.
- IndexedDB is the only holder of the refresh token, never cached in tab memory, and every refresh runs inside `navigator.locks.request('slimm-refresh-<account>')`: read the token, refresh, write the new token, then release; after taking the lock a tab first checks whether a peer already rotated (the existing tab access-token share) and skips its own refresh if so (2h/2j: two tabs of one account, one refreshes, then the other, and both together after a simulated sleep; neither is signed out and no reuse warning is logged).
- The client calls `navigator.storage.persist()` after sign-in only where it resolves without a prompt (checked with `navigator.permissions.query({name: 'persistent-storage'})`; never a new dialog on Firefox); when storage was evicted, the tab falls back cleanly to the sign-in screen (2h test).
  Safari's tracking prevention deletes script-written storage after 7 days without the member using the site, so on Safari (not home-screen web apps) a web sign-in lasts 7 days of non-use instead of today's 30 (owner decision, section 9).
- Modes: while the server is `off`, and in every insecure context, the web client keeps today's cookie flow unchanged and makes no P-256 key; the migration below runs only on a client's first sealed session under `offered` or `required`; after migration, if the client meets a signed `off`, it refreshes in plain with its bound token plus a P-256 proof over that `off` hello's transcript, naming that hello's session id; every hello, `off` included, records (session id, transcript hash, time) in the unbound pool on a best-effort basis (the minimal `off` reply still goes out if recording fails), and the server accepts the proof only for a recorded transcript under 2 minutes old, once per (session, counter), in every mode (2h: a proof over an unrecorded transcript, or a second use, is refused in `off`); and the server never sets a cookie for a bound account (2h: sign-in and refresh work against `off`, against `offered`, after a switch from `offered` back to `off`, and on a plain-http LAN origin).
- An old-build tab still open when a sibling migrates loses its cookie refresh; a fresh password sign-in in that tab still gets its own new cookie family (not the migrated one); the first refresh of every new-build page load in a secure context goes out with `credentials: 'same-origin'` (the cookie already crossed Cloudflare on the navigation, so this exposes nothing new), and the server clears every `__Host-slimm_rt_*` it receives for an account that holds a bound family and revokes that cookie family (2h: after the old tab reloads, no `__Host-slimm_rt_` cookie appears on any later request, and replaying the old cookie through a sealed migration refresh is refused) (2h: old-build and new-build tabs of one account, the new one migrates, the old one passes its access-token expiry and reloads; no repeated sign-out loop, and the reload ends signed in).
- Migration: one refresh sent with `credentials: 'same-origin'` presents the old cookies on the outer request and names every account the origin holds, each with its own P-256 public key; the server returns a bound token for each cookie it can verify, inside the sealed response, and only then `sealed.rs` lifts onto the outer response `Max-Age=0` clearing headers for those `__Host-slimm_rt_*` cookies, dropping any other inner `Set-Cookie`; a cookie for an account no tab holds is cleared after a set time.
- Verify (2j): after the first post-upgrade load, no `__Host-slimm_rt_` cookie appears on any navigation, static asset or API request, including a jar that held two accounts; tab A signed in as X and tab B as Y both migrate, both reload, and both stay signed in; the token replayed outside the seal or without the key does not refresh.

### 3.4 Every client network path goes through the seal

Sealing wraps every `http.Client` the API package hands out, `DirectRoute.pinnedClient` and every `send(over:)` client included (the connection test builds its own), so every caller inherits it (the connection test, `fetchBytes`, attachment uploads both whole-file and parts, `openDownload`, diagnostics, the bandwidth test, and the unvouched probe client, which also carries password reset: whenever the key store holds a pin for the address, it handshakes under that pin and follows its sticky and proven state, falling back to the `/version` identity only for an address with no pin (real trust on first use), and a pin mismatch is a connection error, not a re-pin (the key store is injected into `probeApiProvider`; 2i/2j: with a sticky pin, a proxy substituting its own key gets a connection error and no reset code or password appears in its log)).
Paths that bypass the seam today:

| Path | Today | Fix |
| --- | --- | --- |
| Native inline video (`attachment_video_source_io.dart`, `attachment_video_reopen.dart`) | libmpv fetches with a bearer header | a loopback proxy on 127.0.0.1 with a per-launch random path secret answering libmpv's range requests with sealed range fetches; on iOS and Android it rebinds on resume (same port where possible) and reopens open media; checked on Linux, Windows, iOS and Android (macOS joins once a distributable macOS build exists; its release entitlements then need `com.apple.security.network.server`) |
| Web video (`attachment_video_source_web.dart`) | raw XHR with bearer | the sealed client with a progress callback, decrypting records as the fetch stream delivers them and building the Blob from per-record plaintext parts, never holding the whole ciphertext or one concatenated plaintext copy (a web-video peak-memory check on mobile Safari and a mid-range Android browser, with a video near the largest the web plays today) |
| Web uploads (`upload_send_web.dart`) | raw XHR with bearer | XHR carrying a sealed body to `/s` |
| Web downloads (`download_target_web.dart`, `/downloads/{token}`) | iframe navigation to a capability link | a service worker scoped to `/app/_dl/` only (so it never sits in front of the app's other requests) runs its own `/s/hello` with the pinned identity key from the page, never session keys, and serves `/app/_dl/<id>` by redeeming the download capability the page minted inside sealed range fetches, so it needs no access token and survives the tab closing; the first sealed redemption returns, inside the sealed response, a renewal grant for that one target, bound to the user and the auth session in its claims (not to the sealing session) and valid while that auth session lives, at most 24 hours; after any re-handshake the worker redeems the grant to bind its new session and continues, with the server rechecking permission and that the auth session is live; the worker keeps one sealing session per (server origin, device); tests run a download past 60 seconds and past 2 minutes with a forced `409` re-handshake in the middle, a concurrent download from a second same-origin account and one from a cross-origin server, and drop the connection 5 minutes in and resume from the worker with the tab closed; keep-alive and a resumable range loop; Safari falls back to a buffered blob up to a size limit, beyond which it points to the native app; `frame-src` gains `'self'`; tested with a download longer than 15 minutes and on a first, uncontrolled load |

- The sealing client seals only requests to the server's own origin; `/cdn-cgi/*` (the connection panel's trace, answered by Cloudflare) and other hosts pass unsealed and are exempt from sticky sealing because they carry no credential (test: the trace carries no `Authorization`).
- An api-package test fails if `send(over:)` or the diagnostics sender is given an unsealed client.
- The loopback video proxy runs inside the sealing isolate, so decrypted media never enters the UI isolate; for each range read the sealing isolate asks the UI isolate for the current access token, seals the inner request with the token inside, and the UI isolate sends only the opaque record; on an inner 401 the sealing isolate asks the UI isolate to run its normal refresh and re-seals under a fresh counter (2f/2j: no `authorization` header on any outer request during playback and seek); 2f checks playback on a fresh Windows VM against a less common CA, over the LAN direct route, and across an access-token refresh mid-playback.
- `<id>` in `/app/_dl/<id>` is an opaque random handle with no authority; the page hands the capability to the worker by `postMessage`, so it never appears in a URL, and navigates the frame only once the `/app/_dl/` registration is active; otherwise (worker installing, no service workers, private window) it takes the buffered-blob fallback (2j: no capability or grant in any request path, including those cases).
- The official worker lives at one unversioned script path (any version only in the query string); every service matches it on the path alone, ignoring the query and accepting both `/app/_dl/` and the Traefik-stripped `/_dl/` forms, and any `Service-Worker: script` request inside that scope gets the current official worker, never `Clear-Site-Data` (2g: register the previous build's worker, deploy a new build, run the update check; web sign-in and drift data survive).
- The download worker is the app's only legitimate service worker besides Flutter's own cleanup worker at `/app/flutter_service_worker.js`, which keeps being served unchanged and without `Clear-Site-Data` (a no-wipe case in the eviction test): every service that answers on the slim-m hostnames (the server's outer router next to `/s`, the web client nginx and the site container) answers any `Service-Worker: script` request other than the official `/app/_dl/` worker with a script that unregisters itself and reloads its clients, with `Clear-Site-Data: "storage"` (test: a worker registered at scope `/` from a non-`/app` path is gone after an update); that answer always carries `Cache-Control: no-store, private`, set at nginx's server rewrite phase so no location header can apply, and is never given in place of a real cacheable asset: for real asset paths (`/app/main.dart.js`, hashed workers) the app's boot-time unregistration is what evicts, and `Clear-Site-Data` appears only on the uncacheable answer (2g/2j: a `Service-Worker: script` request for `/app/main.dart.js` through a caching proxy, and through Cloudflare on prod before step 4, followed by a normal load, which gets the real asset), and the app unregisters any other registration on boot, so a worker planted by a transient active attacker is evicted within the browser's roughly 24-hour update check; a transient attacker can also plant a long-cached entry point (`/app/`, `flutter_bootstrap.js`, `main.dart.js` served with a year-long cache header), and a deliberately planted one (wrapping fetch, relaying the hello elsewhere, setting its own CSP) survives anything the server can send, so this is a stated residual (section 1, section 9), not something the plan claims to close; as hygiene against accidental or naive stale entry points, the official worker, when it installs or updates, re-fetches only the unversioned entry points (`/app/`, `/app/index.html`, `/app/flutter_bootstrap.js`, `/app/version.json`) with `cache: 'reload'`, leaving the versioned bundle cached; no `Clear-Site-Data: "cache"` is ever sent, since it would force a full cold download of the web app.
- The Jellyfin direct player (`media_kit_direct_player.dart`) talks to the member's own Jellyfin, not slim-m, and is out of scope.
- A source-reading gate (existing scrubbers) fails on a new raw `link.client`, `XMLHttpRequest` or `Media(url, httpHeaders:)` aimed at the slim-m server outside `client/packages/api`, with third-party origins exempt.
- The service worker's record layer is JavaScript, so the 2a test vectors run against it in CI too.
- Web media cache: a persistent plaintext cache for immutable content (avatars, emoji, previews, originals) in Cache Storage behind the existing `ByteCache` interface, with the native ceilings, so a reload makes no repeat media requests.
- Outer responses the server did not seal map to connection errors (3.2); outer headers such as `cf-ray` stay readable (inner `Retry-After` is read after opening); progress callbacks report plaintext bytes.
- The connection panel reads the colo from outer headers, and after 1c its signalling row shows a direct route; copy and tests change with it.

### 3.5 Calls

- Join tokens and call control travel inside the seal.
- 1c: the LiveKit hostname becomes DNS-only, taking Cloudflare out of every part of a call.
- Phase 4 (spike first): frame encryption with server-distributed room keys delivered only over the sealed WebSocket, never in the LiveKit token, attributes or metadata; the listener and bot participants (`slimbots` publishers such as `!watch`, over their sealed WebSocket from 2k, enabling `livekit.rtc` E2EE) receive the key, so transcripts, voice commands and bot media keep working.
  Spike exit criteria, all required: an encrypted call with the app's worklet-wrapped track works on Chrome, Firefox and Safari web and on the Linux and Windows desktop fork, with CPU acceptable on the lowest supported Windows machine and a low-end browser in a 10-speaker room with video and a 720p screen share (any failing platform blocks turning frame encryption on); a `!watch` publish and a voice-bot receive work in an encrypted room against the real `livekit` Python package (not the slimbots fake); audio dropouts at 5% loss match today's RED-on baseline (the shipped `livekit_client` disables RED under E2EE, so this needs a fork patch); no audible or visible gap on join or leave (ratchet on join, rotate on leave and on an hourly timer well under the shortest RTP timestamp wrap, key delivered before use; a multi-hour `!watch` publish crosses at least one timed rotation without a gap); CPU, battery and thermals acceptable on the lowest supported phone during a 720p screen share and in the listener for a 10-speaker room.

### 3.6 Inside the host

- Compose: a dedicated `internal: true` network for server, listener and LiveKit API; the connectors egress network keeps reaching the server (the supervisor itself runs with no network); only the reverse proxy and LiveKit's media ports touch the outside.
- Production (1b): a slim-m-only edge network that Traefik joins (`traefik.docker.network` set to it), holding every container Traefik routes for any path on the slim-m hostnames: the server, LiveKit, the listener, the web client (`/app`) and the site (`/privacy`, `/support`); `slim-m-beta` and `slim-m-review` get their own edge networks and their own LiveKit instance with its own key, its own forwarded UDP range and TCP fallback port (an owner-only router-forwarding step, or carved out of prod's forwarded block) and its own TURN hostname on Traefik's 443 SNI router (verified with an off-LAN call on beta from a phone on mobile data), so after the rotation prod's LiveKit secret is held only by prod's server and listener (the webhook-to-beta wiring goes away), and each carries its own explicit sealing mode in its environment; the review server follows prod's version (a Watchtower label) instead of drifting; the `8095` publish is removed and the host-network bots reach the server over the LAN direct route (`https://slim.npc-server.top` resolved to 10.0.0.100 through `extra_hosts`), which is Traefik's published 443, a DNAT flow the output rule exempts, inside the LAN allowlist and off Cloudflare (a `127.0.0.1` publish would go through `docker-proxy` as a host-originated connection that the output rule drops); then the listener, LiveKit API and supervisor secrets rotate.
  Every host-network container that stays (the bots included) gets `cap_drop: [NET_RAW]`, and, with the edge and internal network subnets pinned in prod's compose override (ipam config) and the same literals used in the rule, an output-path rule (an nftables table with an output hook at a priority after Docker's nat, installed by a systemd unit that runs after Docker and checks at start and on a timer that `docker network inspect` still reports those subnets, alerting if not; `DOCKER-USER` only sees forwarded traffic) drops new host-originated connections to the slim-m edge and internal subnets except conntrack DNAT flows for the published ports; the host-network bots use the LAN direct route above, so no exemption is needed.
  Verify, positively first: with the nftables unit active, a host-network bot answers a command and a voice bot joins a call; then, from a container on `traefik_proxy` and from a host-network container, nothing can reach the server, LiveKit or listener bridge addresses directly; a container on `traefik_proxy` cannot reach the server, LiveKit, listener, web client or site, cannot answer for `/app/main.dart.js` or `/privacy`, cannot reach the host's `:8095`, and sees none of their traffic.
- Origin (1b, now, since the IP is already public): an `ipAllowList` middleware on the slim-m router only is the origin control, its Cloudflare ranges kept current by a timer that fetches Cloudflare's published IPv4 and IPv6 lists, rewrites the file-provider entry and alerts on any change or failed fetch; Cloudflare Authenticated Origin Pulls cannot be used on `slim.npc-server.top`, because Traefik chooses client-certificate rules by SNI before any router rule runs and the LAN direct route and the host-network bots dial that same SNI without Cloudflare's certificate (it would need a separate direct-route hostname); the list, allowing Cloudflare's ranges plus the LAN ranges the direct route uses, judged on the TCP peer.
  Verify: the direct route still works (`curl --resolve slim.npc-server.top:443:10.0.0.100`), WAN-direct to the main hostname is refused, TURN/TLS is unaffected.

### 3.7 Plain routes, and what each exposes

| Route | Exposes | Treatment |
| --- | --- | --- |
| `/app` static files, `/version`, `/healthz` | nothing secret | plain |
| `POST /s/hello` | ephemeral public keys and nonces only | plain by design |
| `GET /ws` upgrade | nothing (the ticket moves in the first, sealed frame) | plain upgrade; under `required` an upgrade that does not offer `slimm.sealed.v1` is refused at the upgrade, before a socket slot is taken, unless it comes from an exempt address under the same rule as REST (section 5) |
| `/cdn-cgi/trace` | nothing (answered by Cloudflare) | plain |
| `/invite` landing page (new form) | nothing to a passive observer; an active proxy can rewrite the page and read the code whenever a link is opened in a browser | plain static page; single-use or short-lived invites limit the damage, and a join through a harvested code shows up as a new member |
| `/invite/{code}` page and `/invites/{code}/icon` (old form) | the invite code, which grants membership | plain for links already shared |
| `/links/*/callback` (Discord, Steam) | the one-time OAuth code and the handoff code the page renders | plain; the handoff code is bound to the starting member, as today, and is completed only through the sealed `/me/links/{provider}/complete` call with that member's bearer, so neither code is usable on its own |
| `/downloads/{token}` | the file | replaced on web by the worker; native downloads through the API client |
| inbound `/webhooks/{id}/{token}` | the webhook token and payload on every delivery | plain; third parties call it; webhook-authored messages are forgeable by Cloudflare |
| `/voice/webhook` from LiveKit | participant events | internal network only after 1b |

### 3.8 At rest

- Blob format (`slim-m blob v1`, one format for finished blobs and resumable upload sessions): a small header with a version and 32 random salt bytes, then independent 64 KiB plaintext chunks, each ChaCha20-Poly1305 under `HKDF-SHA256(data-key subkey, salt, "slim-m blob v1")` with nonce = chunk index || last-chunk flag.
  Stored length maps directly to plaintext offset, so range reads open only the chunks they touch, from async code without holding a blocking thread across a client-paced response (test: 600 slow concurrent range readers leave sign-in p95 and a small attachment fetch within budget).
  Upload sessions keep their salt in `meta.json`, write whole chunks, and keep a part's trailing partial chunk in a separate pending file that the next append rewrites, sealed under a separate subkey (`"slim-m blob v1 pending"`) with a random 192-bit XChaCha20-Poly1305 nonce on every write, so only a completed chunk or the final chunk at `place` uses the index nonce and no (key, nonce) pair ever seals two plaintexts (known-answer test: two appends never produce two pending ciphertexts under one nonce), so a dropped connection or a restart never loses acknowledged bytes and the resume offset stays exact; `hash_file` decrypts; at `place` the final chunk is rewritten with the last flag and the file is renamed to its keyed name (test: a part cut mid-chunk, a server restart, a resume at the reported offset; the sha256 is right and no plaintext is under the media root).
  Uploads therefore never write plaintext to disk (test: no plaintext byte of an upload appears under the media root, including on a failed or aborted upload); a test checks that identical content gives different salts and ciphertext, with a known-answer vector.
- Every other writer under the media root goes through the same `media::write_sealed` and `open_blob` pair with keyed names (`HMAC(subkey, sha256) || suffix`): image previews and first-frame stills, the `.orig` original kept beside a compressed photo, data-export archives and their `.work` and `.part` scratch, and compression temp output; the sweep covers existing previews and originals (or deletes previews so they regenerate sealed); the no-plaintext test covers preview generation, photo compression and a member export.
- Files are named `HMAC(data-key subkey, sha256)`; the database still holds the plaintext hash until the database spike lands, which the docs state.
- Every blob read goes through one `media::open_blob`, enforced by a source gate; on NotFound it re-resolves the name once (the new file is always written before the old one is deleted, so one retry finds it), so a read racing the sweep's rename never fails (integration test: a reader loop during the sweep of the same blob sees zero 5xx); room accounting counts logical bytes.
- Per-blob columns written by the server (stored name, ciphertext size, ciphertext SHA-256) cover attachments, kept originals, emoji and every other content-addressed writer, written in the same step as placement and the sweep rename (write the sealed file under its new name, update the row, then delete the old file), with the digest taken from the file actually kept; `durable.rs`, `backup_lib`, `backup_side_files`, `backup_prune_mirror`, `restore_drill_lib`, `backup_coverage`, `restore_plan` and `restore_lib` read these columns (`_referenced_files` takes each name from the stored-name column and `_data_directory_holds` compares ciphertext size and digest), so no backup or restore container ever needs the data key (`scripts/lib` test: a backup, a drill and a full `restore.py` against a database mid-sweep, with old-name and new-name rows and a deduplicated upload, restoring with no gaps and no `--allow-missing-files`, after which the server serves those attachments).
- Blob sealing sits behind its own operator setting, `SLIMM_BLOB_SEALING`, compiled-in `off` until the 3a measurements pass (a CI test asserts the default); prod turns it on through the compose override as a named step, and self-hosts get it as the default one release after prod has run it.
- Blob sealing, for new uploads and the sweep alike, also starts only once the data key is recoverable: exported and confirmed in the admin flow, or loaded from `SLIMM_DATA_KEY` or `SLIMM_DATA_KEY_FILE` outside the data volume; until then blobs stay plain and the admin view says why, so an ignored alert can never turn a restorable backup into an unrestorable one (test).
- 3a ships with its own migration (a blob-format marker applied before the sweep), so a pre-3a binary refuses to start rather than writing plaintext under old names; OPERATING.md names it a rollback floor next to N.
- The sweep seals existing blobs newest first, throttled by bytes per second, paused during uploads, writing each sealed copy beside the original with an atomic rename; before it starts, and continuously, it checks the backup target has room for one more full copy of the media directory and pauses when it does not; measured on a copy of the production media directory, including nightly backup duration and target growth.
- Retained backup snapshots keep referencing plaintext blobs until their normal retention lapses, which section 1 states; the operator can expire them early through an explicit prompt; old Litestream generations likewise.
- Database: a spike on SQLite3 Multiple Ciphers keyed from the data key.
  Exit criteria, all required: 24 hours of continuous Litestream 0.3.14 replication under the loadtest with health green; `backup_lib` snapshot and mirror; the restore drill; an operator read path; write p95 and FTS query p95 within budget; the `.sqlx` workflow.
  Each in the shipped images or with a named replacement image; otherwise the plan documents full-volume encryption for operators instead.
- Plaintext until 3b, stated in OPERATING.md so no operator assumes otherwise: the database (including `attachment_text_fts`, the extracted text of uploaded files, and `space_themes.picture`, the member-uploaded theme backdrops, which 3a does not seal), freed database pages and the WAL after deletes (no `secure_delete`), module stores and logs.
- Module data stores (`/data/modules`, one SQLite file per module with `data.store`, which can hold copies of message content through `message.created`) join the 3b scope: keyed from the data key with the same cipher as the main database if 3b adopts one, and named in its exit criteria, including the backup and restore paths that copy the modules directory; until then section 1's data-volume row covers them as plaintext.
- `DataKey` keeps the raw key bytes to derive subkeys, with a key-version byte.

### 3.9 The data key and the identity seed

- The identity seed is sealed under the data key through a schema migration that adds a `secret_key_sealed` column; the copy into it and the clearing of `secret_key` happen only once the key is recoverable, by the same gate as blobs (3.8), so on an install whose key still sits only in the data volume the seed stays raw and a database-only restore keeps the server identity (test); clearing `secret_key` runs with `PRAGMA secure_delete=ON` on the UPDATE (zeroing the freed cell) followed by `PRAGMA wal_checkpoint(TRUNCATE)`, with no full `VACUUM` on a live server; then a fresh Litestream generation starts and earlier generations are deleted; before the seed is cleared, every `slimm.db*` file in the data directory other than the live database, WAL and SHM (`.before-restore-*` copies, ad hoc `.bak-*` copies; on prod `slimm.db.bak-tickets-20261017T020000Z`) is destroyed or recorded as kept, and `restore_lib`'s move-aside warns after a sealed restore that the moved copy may hold the raw seed (test: no 32-byte seed anywhere in the whole data directory after sealing); the 1e runbook expires or destroys every pre-1e backup snapshot, replica generation and volume snapshot, or records which are kept; once sealed, so a pre-1e binary refuses to start instead of deriving wrong keys (test: no 32-byte seed remains in the legacy column); 1e is a rollback floor; and and every read of it (`load_or_create`, `derived_key`, `sign_proof`) goes through one function that takes the `DataKey`, with a test that every derived key is byte-identical before and after sealing, iterating one list of purposes that a source gate also checks (connector deployment, module caller v2, link-preview image, download link), so a database copy without the key cannot sign handshakes.
  A lost data key already loses every attachment after phase 3, so the earlier reason not to seal the seed no longer holds; losing it now also changes the server identity and invalidates connector and module credentials, which the restore docs say plainly.
- The data key and the backup age identity are exported only out of band, never through an app response (which before phase 2 crosses Cloudflare in clear): a `slimm-server export-data-key` CLI (or `docker compose cp`) that the admin confirms by typing a short checksum back into the app; the in-app prompt records only that confirmation and the public age recipient; Litestream's sidecar builds its `age:` block from recipient and identity files the operator mounts.
- Before anything new is sealed: `has_sealed_secrets` counts the seed and sealed blobs, so the startup guard never mints a fresh key over sealed data; `restore.py` refuses a sealed database without `--data-key-file`; an admin alert stays up until the key has been exported once.
- `SLIMM_DATA_KEY_FILE` is added (for Docker secrets under `/run/secrets`), with the same guard; a set but unreadable or missing `SLIMM_DATA_KEY_FILE` is a fatal startup error naming the path and the uid it needs (the server runs as uid 65532), never a fall-through to the in-volume file (test), and the 1e step makes the host file readable by that uid (or uses `SLIMM_DATA_KEY` in the override) and verifies the key source the server reports at startup; the loader order is `SLIMM_DATA_KEY`, then `SLIMM_DATA_KEY_FILE`, then the in-volume file, and if an in-volume file exists beside one of the others and differs, the variable's key is used when it opens the sealed rows (TOTP, module secrets, the seed once sealed), the stale file is ignored and an admin alert names it as deletable; startup fails only when the variable's key cannot open the sealed rows and the file's key can, with a message saying to swap them (test: an install with a stale differing file and `SLIMM_DATA_KEY` set starts on release N and alerts); `restore.py` does not place the key in the data directory when the deployment uses either variable, and only checks that it opens a sealed row, through a `slimm-server check-data-key --db <path> --key-file <path>` subcommand run from the server image as a restore step (the stdlib-only Python cannot open NaCl secretbox); 1e moves prod's key off the data volume to it as a named step with the verification below, and an admin alert stays up on any install whose key file sits in the data volume; relocation copies the key there or into `SLIMM_DATA_KEY`, verifies it opens a sealed row, and only then allows removing the file from the data volume.
  These variables live in the compose file or override, since Watchtower keeps only what the running container has and a recreate from compose would drop them.
- `SLIMM_DATA_KEY_ALLOW_NEW` over a sealed seed and sealed blobs re-mints the identity, marks the sealed blob rows lost, and raises an admin alert printing the new fingerprint; OPERATING.md says members must then re-pin with the fresh fingerprint or a fingerprinted invite (test of the documented outcome).
- `deploy/README.md` and `docs/OPERATING.md` are rewritten to say the key now protects attachments and the server identity.
- Test: a database copy plus a freshly minted data key cannot produce a handshake a pinned client accepts.

### 3.10 Edges

- Plain http from the internet: decided from the trusted proxy's `X-Forwarded-Proto` or the addressed host, never the peer alone; link-local, ULA, global-on-LAN IPv6 and 100.64.0.0/10 count as local; a loud warning plus admin alert for one release, then refusal; the server sends HSTS itself on https.
- `SLIMM_LIVEKIT_URL` and the listener's LiveKit URL go through `sidecar_url`, warning for one release before refusing to start.
- Push: on prod the server-to-relay hop goes to `slim-m-relay.npc-server.top` through Cloudflare, which sees the relay bearer, every device's push token, `kind` and timing; and because envelopes are anonymous sealed boxes to push keys registered in clear, an active Cloudflare could forge notifications (fake DMs, sign-in notices, call rings) and deliver them through the real relay.
  So 1b puts `slim-m-relay-server` on a dedicated relay network that only prod's server, beta's server and the relay join (the relay keeps a network with internet egress for APNs and FCM), points both `SLIMM_PUSH_RELAY_URL`s at it directly (a private `http://` URL `sidecar_url` already allows), drops its public Traefik route once no other deployment uses `slim-m-relay.npc-server.top`, then rotates the key prod and beta share; the relay binds each device push token to the key id that first sent to it and has no in-place rotation, so a relay release first adds `POST /admin/keys/{id}/rotate` (reachable only on the relay network), which keeps the key id and replaces only the stored hash, and the rotation uses it (verify with existing devices whose tokens were bound before the rotation, an iPhone and an Android phone signed in to both prod and beta, and `relay_forbidden_total` stays at zero).
  With the hop off Cloudflare and the bearer rotated, nobody between server and relay can see push metadata or deliver a forged envelope; envelopes stay unsigned and push keys are not rotated, because a forger would still need the relay bearer, and signing or per-server keys would need the iOS notification extension to read pins it cannot reach on a locked phone.
  The cleartext `kind` is left alone (every client and the relay route on it); OPERATING.md notes that a self-host whose relay URL crosses a TLS-terminating CDN exposes push metadata and the relay bearer to it.
- Backups: a `slim-m-backup` image built in `main-builds` (native per architecture, cosign-signed, with a `docs/ci.md` row) carries a checksum-pinned `age`; both the backup and restore services use it; age encryption is opt-in through a one-time admin prompt; the nightly drill checks structure and compares each ciphertext file's SHA-256 against the one recorded when it was written (catching bit rot without the identity), and a documented manual drill with the offline identity checks authentication tags and does a full restore; `scripts/lib` tests cover both branches and that compose references the image.
- Turning on age for Litestream also moves the replica to a new path (a suffixed `LITESTREAM_S3_PATH`), so a new generation starts, and the sidecar refuses to start with age configured against a path whose newest generation is plaintext; this is folded with 3.9's fresh-generation step so 1e makes one transition (drill: plaintext replica, then opt-in, then healthy replication and a full restore with the identity).
- Litestream stays on 0.3.x, the last line with age, noted beside the pin and checked in CI; its age identity must live with the sidecar on the host (it decrypts the last segment at startup), which protects a bucket holder but not a host holder; a drill restarts replication against an existing encrypted replica.
- Docs that claim encryption that was never built are corrected.

## 4. What does not change

- Everything the server does with content: search, transcripts, voice commands, `/tts`, link previews, bots, modules, moderation, exports, push previews, retention.
- Sign-in, recovery by admin reset codes, adding devices, the five words.
- The UI, except the connection panel's signalling row and, on the phone join screen, a field to paste an invite link.

## 5. Rollout

1. The compiled-in default is `off` (which still answers handshakes, signed `off`) until every phase 2 exit gate passes; a CI test asserts the default.
2. Server and client are separate release lines (server 0.11x, client 0.14x today); "server release N" and "client release N+1" below mean the first release on each line that carries sealing.
   Server release N ships sealing; client release N+1 handshakes with every server that answers `/s/hello`, follows the signed mode, and records sticky sealing.
3. Gate: phase 2 exit (section 6) on prod-like infrastructure, including the 2j recording-proxy scenario as a required run.
4. Prod flips to `offered` by writing `SLIMM_SEALED` (and later `SLIMM_PLAIN_PEERS` and `SLIMM_DATA_KEY_FILE`) into prod's compose override, not only onto the running container, so a later `docker compose up -d` keeps it; a server that has sealed sessions before raises an admin alert when it starts in a lower mode than it last ran in; self-hosts get `offered` as the default in the release after prod has run it.
5. Before `required`: every bot, the arr bots and the host-network fleet included, seals through `slimbots` (2k); `slimbots seal-proxy`, built on the same Python client, listens on 127.0.0.1 and forwards to the server sealed, so plain curl, raw WebSocket, other-language bots and REST agents keep working unchanged, and `docs/bots/building-bots.md` is rewritten to match; connectors stay plain on the connectors egress network, which `docker-compose.connectors.yml` and prod list in `SLIMM_PLAIN_PEERS`.
   The gate is measured, not assumed, after the client floor (step 6) is set: while in `offered` the server counts plain authenticated requests and WebSocket upgrades per credential from outside `SLIMM_PLAIN_PEERS`, devices and bots and connectors separately, an admin view lists them, and `required` is flipped only after the bot and connector counts have been zero for a set period and the device count has reached zero behind the floor; OPERATING.md's runbook gives this order.
6. (Before the step 5 measurement settles, and only once that release is live and installable on every distribution channel the community uses: App Store, Play, Flatpak, COPR, Windows; the owner chose a required update, and this step doubles as the test of the update-required screen on each platform) `SLIMM_MIN_CLIENT_VERSION` is set to the first sealing client release on the client line (recorded in OPERATING.md and the release notes by the release checklist, so operators do not take a server-line number) (the signed-out client also checks the floor from N+1 on; a signed-out client older than that sees a generic sign-in error, which is accepted); `SLIMM_SEALED=required` follows once the step 5 counts allow it.
7. A plain request refused under `required`, `/auth/refresh`, `/auth/login` and the `/ws` upgrade included, gets `426` with a `sealing-required` code in the body, never `401`, so an older client keeps its stored session and shows its too-old gate instead of signing out (2i/2j: a pre-N+1 build with a stored session and an expired access token, opened against `required`, shows the gate and keeps its session; after updating it continues without signing in).
   Order of rules: a plain request is exempt when its TCP peer is in `SLIMM_PLAIN_PEERS` and it carries no forwarding headers (`X-Forwarded-*`, `Forwarded`, `X-Real-IP`, `CF-Connecting-IP`); any plain request carrying forwarding headers is refused as proxy-like whatever the peer; startup warns when a `SLIMM_PLAIN_PEERS` entry overlaps `SLIMM_TRUSTED_PROXIES` (tests include the e2e harness on loopback).
   `required` refuses every plain request except the 3.7 table and requests whose resolved client address (the trusted-proxy logic of `limit_key`, extracted into one shared function) is in the operator's `SLIMM_PLAIN_PEERS`; there is no implicit loopback exemption, because a same-host proxy (nginx, Caddy or cloudflared pointing at 127.0.0.1) would make every member look local; OPERATING.md warns that listing 127.0.0.1 also exempts such a proxy, and plain traffic from a proxy-like hop (hops 0 with forwarding headers present, or a trusted-proxy peer) is refused with an admin alert.
   Tests: a plain bot token through a trusted proxy from a public address is refused; hops 0, a loopback peer and an `X-Forwarded-For` header is refused; a plain connector call from the egress network is accepted while the same call from a public address is refused.
8. Pre-switch credentials: the step 5 admin view lists refresh families whose first sealed rotation came from a different address or network than their last plain one, with a revoke action; and, as an owner decision because it signs out dormant devices, at `required` families whose last rotation was plain and that have not rotated sealed within a set window are revoked (2i test for both); admins are prompted to rotate bot tokens once the bot has a pinned fingerprint (rotation without a pin only helps against passive observers; webhook tokens stay visible on every delivery).

## 6. Phases

Effort: S under a day, M a few days, L a week or more.

### Phase 1: quick wins

- 1a. Correct the docs (S).
- 1b. Production: slim-m edge network, every slim-m service off `traefik_proxy`, secret rotation, origin allowlist (M).
- 1c. Production: every LiveKit signalling hostname a slim-m server hands out (prod, beta, review) DNS-only (S, Cloudflare dashboard); because Cloudflare hosts the zone's DNS, these records stay redirectable by an active Cloudflare, which the calls column already accepts until phase 4; the 1b verification checks each server's `SLIMM_LIVEKIT_URL` host resolves to the origin, not Cloudflare.
- 1d. Plain-http and LiveKit URL warnings, server-sent HSTS (M).
- 1e. Data key protection and seed sealing from 3.9; the backup image and opt-in encrypted backups and Litestream (M to L).

### Phase 2: sealed sessions

- 2a. Specification and test vectors: handshake, key schedule, records and padding, WebSocket subprotocol and socket keys, the nonce-allocator rule (S to M).
- 2b. Server: `/s/hello`, `/s`, the hello limiter and pools, records, inner rebuild, shared composition, the lost-session signal, `SLIMM_SEALED`, the plain-request counter and its admin view, OpenAPI entries and client schema allowlist (L).
  The route-walking gates either build the shared composition (and `connectors/route_walk` stops calling `http::router` directly) or exclude `/s` and `/s/hello` with a stated reason, covered instead by the 2i sealing tests; both operations join `unauthenticated_refusal`'s PUBLIC list; `response_contract` gets scripts for the 200 and 409 answers; 429 is documented for the hello class.
- 2c. Client crypto: packaging spike for `sodium` 4.x, then Dart key schedule, WebCrypto suite, sealing isolate (M to L).
- 2d. Client sealing client (every client the API hands out, the connection test included), sticky sealing, error mapping, signed-out floor (M).
- 2e. Sealed WebSocket with per-socket keys on both sides (M).
- 2f. Native video loopback proxy on every native target (L).
- 2g. Web: video and upload paths, download worker with its own handshake, worker eviction rule, persistent media cache, `frame-src` fix; invite links in the fragment form, the static landing page and the join route (L).
- 2h. Web sign-in rework (3.3) and its decision record (M).
- 2i. The pre-`latest` handshake gate in `main-builds` and the `web-latest` browser smoke; raw-HTTP source gate; Rust sealing client in the server test support, running the auth, attachment range, upload session, web session, rate-limit, connector-gate and admin-audit integration tests through `/s` (M).
- 2j. A TLS-terminating recording proxy for the e2e harness and the no-plaintext scenario (M): it sits only on the browser and native-client path, harness and global-setup calls go straight to the stack (listed in `SLIMM_PLAIN_PEERS` for `required` runs), and a check that the proxy log holds traffic from the clients under test keeps an empty log from passing.
- 2k. `slimbots` sealing in Python against the 2a vectors with a pinned identity (`SLIMM_SERVER_FINGERPRINT`, the full 64-hex SHA-256 of the identity public key, printed out of band by a `slimm-server identity-fingerprint` CLI on the host, or copied from an admin-only action on the server identity screen of a native client whose pin is proven, never in the web build (test) and never from `/version`; or a pin file on a volume; when set the bot is sticky and a mismatch or failed hello is a connection error; without it the bot warns at startup), `slimbots seal-proxy`, a release, a rebuild of the prod bot fleet, the bot docs rewrite, and the Python sealing client reused by the loadtest (M).
- Exit: the 2j scenario finds no message text, password, access or refresh token, cookie or attachment bytes in the proxy log, on native and web, across sign-in, refresh, reload, upload, download, video seek, a server restart mid-session and a call join; every cost gate in 3.1 passes; native video seek and resume work on every native target; a multi-GB web download over a throttled link works on Chrome and Firefox, and Safari takes its stated fallback; a web reload of a media-heavy channel makes no repeat media requests.

### Phase 3: at rest

- 3a. `open_blob` and `write_sealed`, the `slim-m blob v1` format for blobs, upload sessions and every derivative, keyed file names, backup and drill changes, sweep, purge of old plaintext copies (L).
- 3b. Database encryption spike with the 3.8 exit criteria, then adopt or document (M).
  Adopted as [decision 0157](../decisions/0157-encrypt-server-database.md), with one criterion open: Litestream 0.3.14 cannot replicate an encrypted database, so its 24 hours were not run, and an encrypted server keeps copies by the nightly backup instead.

Status, 2026-12-04: 3a is built behind `SLIMM_BLOB_SEALING` (off by default): the blob format, `open`/`write` through one blob store with a source gate, sealed uploads and resumable sessions, previews and exports, the recoverable-key gate, `sealed_blobs` (migration 229, the blob-format marker), the backup, drill and restore reading it without the key, and the sweep with its upload and backup-room pauses.
Still open before prod turns it on: the 600 slow range readers measurement, the sweep measured on a copy of the production media directory with the nightly backup's duration and growth, and the operator prompt to expire plaintext backups early.

### Phase 4: sealed calls

- 4a. Spike with the 3.5 exit criteria (M).
- 4b. If it holds: server-distributed room keys, rotation, listener and bot key delivery, and a `slimbots` release plus a prod bot-fleet rebuild before frame encryption is switched on (L).

## 7. Rejected alternatives

- End-to-end encryption: the owner wants the server to read and use everything.
- Moving the main hostname off Cloudflare: the owner keeps Cloudflare.
- Per-request HPKE (plain OHTTP): one X25519 per request on phones and web, timestamps that fail on skewed clocks, no forward secrecy.
- Freshness from a server-supplied time: an active proxy controls it; freshness comes from the client's nonce instead.
- A separate transport key with signed statements (HPKE to a server static key): once the hello carries no early data it adds no property the signed ephemeral exchange lacks, and costs key storage, rotation, epochs and three hand-written HPKE implementations.
- Certificate pinning: Let's Encrypt rotates keys and self-hosters change proxies; the identity pin exists one layer up.
- Universal and App Links for invites: self-hosted hostnames are unknown at build time.
- Mutual TLS between containers on one host.

## 8. Effort

Phase 1 one to two weeks; phase 2 about nine to thirteen weeks in one lane (the server work 2b, client crypto 2c to 2e, native video 2f, web 2g and 2h, and bots 2k can run as parallel lanes, which shortens it); phase 3 about two weeks; phase 4 a one-week spike before any commitment.

## 9. Owner decisions

Decided by the owner on 2026-12-03:

- Web client: accepted as protected against passive observers only, with the spillover stated in section 1 (an active Cloudflare that serves altered web code reads whatever any web member can read and gains any web admin's powers); the web client stays on the main hostname.
- Old clients: encryption becomes a required update. Once the first sealing client release is installable on every channel, the client floor is set and the server moves to `required` (section 5 steps 6 and 7); this is also the deliberate test of the update-required flow for a breaking change, so the step 6 runbook includes checking that screen on each platform before flipping.
- Credentials seen before the switch: admin view only (section 5 step 8); dormant devices are not signed out automatically.
- Web sessions: the bound IndexedDB token replaces decision 0141's HttpOnly cookie (3.3), accepting that Safari forgets a web sign-in after 7 days of non-use instead of 30.

Later on 2026-12-03 the owner changed the threat model: "Do not worry about the scenario where cloudflare is hacked we are treating cloudflare as a better option of safety", and "stop worrying about cloudflare". Cloudflare is a trusted layer, not an adversary. That settles the open items and the scope:

- `livekit.npc-server.top` stays proxied (1c is dropped).
- Invite links keep today's `/invite/{code}` form; the fragment form in 3.2 and its landing page are dropped.
- A changed identity for a sealed server needs the operator's full 64-hex fingerprint on a dedicated screen (3.2).
- Database copies made before 1e are purged rather than rotating the server identity (3.9).

Scope on this branch (`feat/encryption`): the work that does not depend on distrusting Cloudflare comes first:

- Phase 1 without 1c: every slim-m container off the shared `traefik_proxy` network (server, LiveKit, listener, web client, site, beta, review), the push relay on its own network, beta and review on their own LiveKit, the output-path rule and pinned subnets, the data key out of the data volume with the recoverability gate and seed sealing, encrypted backups and Litestream.
- Phase 3: encrypted attachments, previews and exports at rest, the database encryption spike.
- Phase 2 (the sealed-session layer) is deferred: with Cloudflare trusted, what it still adds is protection against networks that inspect https with their own root certificate and against mis-issued certificates. It stays specified here in case that changes; the owner decisions above that only make sense with it (required update, Safari 7-day sessions, the web cookie change) apply if and when it is built.
- Phase 4 (sealed calls) stays a spike for later.

## 10. Resolutions

Round 1 (60 findings) is resolved in draft 2's section 10; every item stands except where later rounds changed it. Entries below that mention statements, epochs or the transport key were superseded in round 4 by the signed ephemeral handshake.

Round 2 (57 findings):

- Replayable `off` and freshness from an unsigned server time (blocker): mode only from a freshly signed handshake, epochs, own-clock `not_after` (3.1, 3.2).
- WebSocket nonce reuse across reconnects (2 blockers): per-socket keys from both sides' socket nonces (3.1).
- Page and worker sharing session keys (blocker, 3 reviewers): one nonce allocator per key, separate handshakes per context (3.1, 3.4).
- First-observation downgrade during the transition: stated in section 1, closed by client N+2 (3.2, 5).
- Identity seed raw in the database: sealed (3.9).
- Other containers can still reach server and LiveKit: every slim-m service off `traefik_proxy` (3.6).
- Bot exemption by TCP peer is meaningless behind Traefik: resolved client address, `SLIMM_PLAIN_PEERS`, arr bots moved, `slimbots` sealing 2k (5).
- Unauthenticated hello flood evicting members: unbound pool, per-address limit, eviction order (3.1).
- Sticky sealing before the gates; default mode; Watchtower: default `off`, gate first, explicit prod flip (5).
- Lost session versus the app's own 401 and streamed bodies: `421` signals before reading, typed error, resend rules (3.1).
- Extra round trips after deploys and on resume: statement in the lost-session answer, cached statement, first request in the hello, cold-start gate (3.1).
- Unknown key after restart: `sealed-key-unknown` (3.1).
- Extension copy and `MatchedPath` breaking audit and connector gate: explicit two-extension copy, shared composition, tests (3.1).
- OpenAPI scanner and test harness wiring: `.route` calls on an outer router, shared composition (3.1, 2b, 2i).
- Missing `GET /ws` and `/s/hello` on the allowlist; unsealed first frame under `required`: 3.7.
- Web migration contradicting `credentials: 'omit'`, other accounts' cookies, XHR: 3.3.
- Universal and App Links do not exist and cannot for self-hosts: paste-to-join only, full SHA-256 fingerprint (3.2).
- `/version` errors and rollback triggering the identity-change lockout: connection errors only, rollback floor, `off` first (3.2).
- Unsealed outer responses and "Trust the new server": 3.2.
- Credentials already seen by Cloudflare: forced sealed rotation and admin prompt (1, 5).
- Truncated streamed bodies: error on missing final record (3.1).
- Compression BREACH and predicate: single-scope only, never with credentials (3.1).
- Outer cap scope: first record only (3.1).
- Origin rule breaking the LAN direct route; origin already public: router-level allowlist with LAN ranges, moved to 1b (3.6).
- `sodium_libs` discontinued, packaging and isolates: `sodium` 4.x with a packaging spike and `runIsolated`, AES availability check (3.1).
- Insecure web contexts: no sealing on local plain-http origins, allowed by the local-address rule (3.1, 5).
- Jellyfin direct player is not slim-m; loopback proxy and iOS resume: 3.4.
- Service worker: frame-src, keep-alive, Safari fallback, JS vectors (3.4).
- age crate API: custom recipient stanza (3.8).
- Database spike exit criteria: Litestream replication, backups, drill, read path (3.8).
- Backup image does not exist: `slim-m-backup` (3.10).
- Docker secret not supported: `SLIMM_DATA_KEY_FILE` (3.9).
- No admin client-version view; signed-out old clients: 2d, 5.
- Key schedule labels and transcript, `hpke` version, session lifetime: 3.1.

Round 3 (36 findings):

- Client N+2 refusing plain would lock out every server not yet sealing, and the kill switch (blocker): dropped; stickiness stays per server; the transition residual becomes an owner decision (3.2, 5, 9).
- A broken handshake path with no way back: minimal pinned signed-`off` path, pre-`latest` handshake gate, runbook (3.1, 3.2).
- Epoch going backwards on restart or restore: `max(persisted + 1, now)`, persisted before signing, bumped on restore, per-identity on the client (3.1).
- Compression oracle through webhooks and invites: no compression of sealed responses; measured budget; per-message compression as the follow-up (3.1).
- Invite codes in plain URLs grant membership: fragment-only invite links, sealed preview, old links listed as leaking (3.2, 3.7, 1).
- Webhook tokens visible on every delivery: stated, rotation prompt dropped for them (1, 3.7, 5).
- Early data in the hello replayable and not forward secret: no early data; hello replay set per key; binding only after the hello; cap behaviour; forward-secrecy row corrected (3.1, 1).
- Hello limiter shared with sign-in; herd gate unrunnable: own class sized for herds, `HelloFailure` for garbage, Python sealing client and distinct addresses in the loadtest (3.1).
- `421` retried by browsers: `409` with markers in the body (3.1).
- Bots behind docker-proxy and connectors under `required`: all bots seal before `required`; connectors exempt by their egress subnet; compose fix (3.6, 5).
- `runIsolated` spawns per call; `sodium` API specifics; fallback below the gate: long-lived `Isolate.spawn`, raw FFI calls, external RFC vectors, parallel decrypt fallback (3.1).
- Connection test clients bypassing the seal; `/cdn-cgi/trace`: every client the API hands out is sealed; own-origin only (3.4, 3.7).
- Safari storage eviction: `persist()`, clean fallback, owner decision (3.3, 9).
- Refresh proofs presignable by an XSS: single-use server challenge and body hash; claim reworded (3.3).
- WebSocket frame drops undetected; record index gaps: strict next-counter decrypt, sequential records, binary frames and cap (3.1).
- Identity signing formats: three context strings and a cross-format test (3.1).
- Download worker scope and token lifetime: `/app/_dl/` scope, capability redeemed inside the seal (3.4).
- WebCrypto X25519 missing on older browsers: Dart and JS fallbacks (3.1).
- Session-to-device binding and account switches: `Authed` slot, re-handshake on mismatch (3.1).
- Pasted-invite joins stripped of identity: identity and sealing mandatory from the first request (3.2).
- Loopback proxy on the UI isolate: runs in the sealing isolate; playback and seek in the jank gate (3.1, 3.4).
- Litestream needs its identity on the host: stated, restart drill (3.10).
- Old signed-out clients: generic error accepted (5).
- CORS for new headers: everything in outer bodies (3.1).

Round 4 (24 findings):

- HPKE layer adds nothing once early data is gone, and the `enc` set grows without bound: signed ephemeral handshake, no transport key, statement, epochs or replay set (3.1).
- Web client and site containers left on the shared network; beta and review servers; the 8095 publish: all moved or bound, verification extended (3.6, 1).
- Web-minted invite links carrying an attacker's fingerprint: native-only `fp` (3.2).
- Hello limiter inside the shared fail-closed map; herd behind one address: own map, fail open, post-start allowance, alert on proxy misconfiguration (3.1).
- WebSocket nonce sent to plain clients breaks today's bots: subprotocol opt-in (3.1, 3.7).
- Non-slimbots bots, curl and REST agents under `required`: `slimbots seal-proxy`, docs rewrite, measured plain-traffic gate (5).
- Implicit loopback exemption swallows same-host proxies: only `SLIMM_PLAIN_PEERS`, proxy-like plain refused (5).
- Web client deploys ungated: `web-latest` browser smoke, web rollback runbook, COPR and TestFlight smoke (3.2).
- Fragment invite landing page cannot do crypto under its CSP; client parsing work unowned: static redirect into the web client, parser work in 2g, unfurl change as an owner decision (3.2).
- Network I/O in the sealing isolate would lose the direct route, root fetching and token refresh: sockets stay in the UI isolate, sealing isolate does crypto only (3.1, 3.4).
- Exact lengths leak passwords: padding buckets, mandatory on auth routes (3.1).
- A planted service worker persisting: worker eviction rule (3.4).
- age stanza nonce reuse; plaintext temp files; blocking threads held by range reads: salted stanza, streaming encryption, async `open_blob` (3.8).
- Sweep doubles the backup target; snapshots keep plaintext: space check, stated retention, early-expiry prompt (3.8, 1).
- Seed read sites and derived keys: one function, identity test, restore docs (3.9).
- `bhttp` streaming: `stream` feature and indeterminate-length encoding (3.1).
- Sealing isolate starving small requests: yield per record, interleaving gate (3.1).
- Route-walking test gates: named in 2b.

Round 5 (21 findings):

- Forged `409` doubling a non-idempotent request: resend only replayable methods or idempotency-keyed requests (3.1).
- Stripped WebSocket subprotocol leaking the ticket from a sticky client: sticky clients require the sealed socket path (3.1).
- Bots have no server identity: `SLIMM_SERVER_FINGERPRINT` pin, table row, rotation prompt tied to it (2k, 1, 5).
- Replay window race sealing two responses under one nonce: atomic reservation before dispatch, per-response key salt (3.1).
- Padding doubling bulk transfers: bounded Padme padding above one record, on body length (3.1, 1).
- Web multi-account migration signing tabs out: per-account bound tokens before clearing (3.3).
- Download worker's 60-second capability and unbound session: capability lives with its sealed session, redemption binds (3.4, 3.1).
- Refresh challenge costing a second round trip: carried in the sealed 401 (3.3).
- Bots in encrypted calls: key holders, exit criterion, fleet rebuild (3.5, 4b).
- Transcript encoding ambiguity: length-prefixed fields (3.1).
- Seed read per hello: unsealed once into memory (3.1).
- Out-of-window counters on bursts; crate versions: typed retry, explicit dependencies (3.1).
- Ed25519 off the web main thread; server suite preference on hosts without AES; unbound pool sizing: 3.1.
- Plain-http LAN web under `required`: unsupported, stated (3.1).
- Two release lines and the client floor: 5.
- e2e harness traffic through the recording proxy: 2j.
- Rollback leaving unopened devices sticky: runbook condition (3.2).

Round 6 (15 findings; one reviewer found nothing material):

- Out-of-window refusal reopening double execution: sealed after the first record, same resend rule as `409`, counters in send order, explicit per-call dedupe flag (3.1).
- age's stream format cannot back resumable uploads: one chunked blob format for sessions and blobs, with pending partial chunks (3.8).
- Previews, stills, originals and exports left in plaintext: every media writer sealed (3.8).
- Sealing blobs before the key is recoverable would make backups unrestorable: sealing gated on a recoverable key (3.8).
- Seed and blob changes without rollback floors: migrations for 1e and 3a (3.8, 3.9).
- Disk snapshots include the key: prod key moved, alert, table rows split (1, 3.9).
- Cold web load costing two extra round trips: refresh proof signs the handshake transcript (3.3).
- Planted root-scope service worker surviving: eviction answered by every service on the hostnames (3.4).
- Loopback proxy token outside the seal: token sealed inside by the sealing isolate (3.4).
- `409` unreadable after a large streamed body: bounded drain and half-close, re-handshake on reset (3.1).
- Server-to-client frames larger than 4 KiB: asymmetric caps (3.1).
- Nightly drill cannot check tags without the identity: recorded ciphertext digests (3.10).
- Rollout order: client floor before the plain-traffic measurement (5).
- Effort: nine to thirteen weeks in one lane; router built once and shared (8, 3.1).

Round 7 (13 findings; one reviewer found nothing material):

- Pending partial chunk reusing a nonce: separate subkey and random XChaCha nonce per write (3.8).
- arm64 builds running software crypto: aarch64 cfg flags, backend self-test, arm64 gate row (3.1).
- Backup tooling cannot find renamed blobs without the key: per-blob stored-name, size and digest columns (3.8).
- Seed sealing without the recoverability gate: same gate as blobs (3.9).
- Download grant dying with a sealing session: renewal grant bound to the auth session (3.4).
- Host-network and privileged neighbours: separate table row, `NET_RAW` dropped, `DOCKER-USER` rule, residual stated (1, 3.6).
- P-256 verification details and context string; proofs only near the hello: 3.3.
- Firefox `persist()` prompt: only where silent (3.3).
- Prod env lost on recreate; silent fall to `off`: compose override, alert (5).
- Half-close not buildable in a handler: dropped, the reset rule covers it (3.1).
- Device mismatch decided after dispatch: checked inside `Authed` (3.1).

Round 8 (11 findings; one reviewer found nothing material):

- Pre-1e copies keep the raw seed, and a plain UPDATE leaves it in pages and the WAL: secure delete and vacuum, fresh Litestream generation, purge runbook, residual and owner decision (3.9, 1, 9).
- `required` refusals signing old clients out: `426 sealing-required`, never `401` (5).
- Exporting the data key through the app before phase 2: out-of-band CLI export with an in-app checksum confirmation (3.9).
- Human-paced unauthenticated flows and post-deploy edits hitting dead sessions: proactive re-handshake rules, expiries in the hello, more resendable calls (3.1).
- OAuth callback binding unbuildable and unneeded: existing member-bound handoff, sealed completion (3.7).
- Beta and review servers holding prod's LiveKit secret: their own LiveKit instance, review follows prod (3.6, 1).
- Download handle carrying a capability in a URL: opaque handle, capability by `postMessage`, blob fallback until the worker is active (3.4).
- Eviction wiping storage through Flutter's legacy cleanup worker: that path exempt (3.4).
- Disk versus volume snapshots: rows split; full-disk encryption for the disk case (1).

Round 9 (10 findings; two reviewers found nothing material):

- Proven pins kept plain by a blocked hello or proof, and the step 5 count blind to an edge relay: marked v2 identity proof decides plain or sealed for proven pins, never failing open (3.2, 1).
- Held and reordered single delivery: arrival-time refusal for held counters, re-handshake and retirement after a timeout, residual stated (3.1, 1).
- Database copies inside the data directory keeping the raw seed: purged or recorded, whole-directory test (3.9).
- Per-device cap blocking honest re-handshakes: least-recently-used eviction on bind (3.1).
- Two web tabs revoking each other's refresh family: IndexedDB only, Web Locks around refresh (3.3).
- Slow links tripping the per-frame body timeout: progress frames (3.1).
- Full `VACUUM` on a live server: secure delete and checkpoint instead (3.9).
- restore.py putting the key back on the volume; loader order: 3.9.
- No source for the bot fingerprint: host CLI or an admin action from the pinned key (2k).
- RTP timestamp wrap under one room key: hourly rotation (3.5).

Round 10 (9 findings; the cryptography reviewer found nothing material):

- Held-delivery refusal versus proxies that buffer large bodies: scoped to single-record requests, retirement only once nothing is outstanding (3.1).
- Proof gate hammering a rate-limited route: a completed hello of any mode settles it, proofs in the hello limiter class, once per launch (3.2).
- Pasted-fingerprint joins against servers that do not seal yet: mode provable, `fp` only from proven pins (3.2).
- LAN plain-http web clients under the sticky rules: insecure-context carve-out (3.2).
- Server events larger than one record: multi-record socket frames (3.1).
- Panics while streaming a sealed body: guarded per poll (3.1).
- Cross-site migration refresh through `/s`: non-safelisted content type, `Sec-Fetch-Site` check (3.1).
- Fragment invites versus an active proxy: residual stated (3.7, 1).

Round 11 (9 findings; the cryptography, architecture and client reviewers found nothing material):

- One-tap "Trust the new server" handing a sealed member to an attacker, and the missing-identity carry-on: removed for proven pins, identity from the signed hello for sticky pins, signed rotations silent, unsigned changes need the five words (3.2, 9).
- Eviction answer cacheable at the edge: `no-store`, never in place of a real asset (3.4).
- Stale in-volume key file locking installs out after the update: the variable wins when it opens the sealed rows (3.9).
- `DOCKER-USER` cannot see host-originated traffic: output-path rule (3.6).
- Pure-Dart fallback offered AES-GCM: ChaCha20 only (3.1).
- A fourth derived key missed by the identity test: one purpose list with a gate (3.9).
- Unbound pool memory unstated: fixed entry budget, lazy compact window (3.1).

Round 12 (8 findings; one reviewer found nothing material):

- Signed rotation statement unspecified and forgeable through the v1 proof oracle: dropped; sealed identity changes need the full key (3.2, 9).
- 55-bit words as the re-pin check: full fingerprint or fresh fingerprinted invite (3.2).
- Padding and no compression multiplying mid-sized JSON: Padme above 4 KiB, wire size as an exit gate on a throttled profile, preset-dictionary fallback (3.1).
- Push `kind` collapse breaking routing: dropped (3.10).
- Web sign-in in `off`, after a kill switch, and on insecure origins: defined per mode (3.3).
- Native libsodium binaries: `sodium_libs` as provider, init in the spawned isolate (3.1).
- Bot fingerprint copied from the web: native proven pins or the host CLI only (2k).

Round 13 (8 findings; four reviewers found nothing material):

- Sealed rotation does not neutralize tokens Cloudflare already saw: residual corrected, dormant devices named, admin view and an optional revoke window as an owner decision (1, 5, 9).
- Output rule dropping the bots' `docker-proxy` path: 8095 publish removed, bots on the LAN direct route, positive verification first (3.6).
- `sodium_libs` is discontinued and `sodium` builds libsodium itself: `sodium` pinned to the version the toolchain resolves (3.1).
- Refresh proofs after a signed `off` need recorded hellos: recorded best-effort, accepted once (3.3).
- Old-build tab after a sibling migrates: its own fresh cookie family, stated (3.3).
- Blob sealing starting on merge: its own default-off switch (3.8).

Round 14 (6 findings; four reviewers found nothing material):

- Push relay hop crossing Cloudflare with the relay bearer and tokens, and forgeable envelopes: relay on the internal network, key rotated, push keys re-registered over the seal, envelopes signed (3.10).
- No backpressure across the isolate hop: credit-based flow control, bounded range fetches, RSS gates (3.1).
- Old-build tab's new cookie family lingering: cleared and revoked on the next new-build load (3.3).
- Unreadable relocated key file: fatal, uid stated, source verified (3.9).

Round 15 (12 findings; one reviewer found nothing material):

- Push envelope signing and device-wide push-key rotation (round 14) unbuildable for the iOS extension and breaking other servers' previews: dropped; the relay hop leaves Cloudflare on a dedicated network and its bearer rotates, which is what stops forgery (3.10).
- Password reset through the probe client ignoring the pin: the probe client honours the stored pin (3.4).
- `bhttp` allocating declared lengths: a hand-written bounded parser (3.1).
- Litestream age opt-in against a plaintext generation: new replica path, sidecar refusal, one transition (3.10).
- zstd fallback decoders unnamed: named per platform, in the spike and the cold-start gate (3.1).
- `ALLOW_NEW` over sealed data undefined: defined (3.9).
- Relay network and verification: dedicated network with egress, real push check (3.10).
- Beta and review signalling hostnames: every one DNS-only (1c).

Round 16 (10 findings; three reviewers found nothing material):

- A pasted fingerprinted link as the re-pin route is itself forgeable: pasted links never re-pin; a dedicated mismatch screen with the operator's full fingerprint; social-engineering residual stated (3.2, 1, 9).
- Fragment invite links breaking for pre-N servers and installs without the web profile: minted only after a completed signed hello; the static page keeps the app handoff and probes for the web client (3.2).
- `credentials: 'omit'` forcing a second connection on every cold load: same-origin credentials for same-origin sealed calls, connections counted in 2h (3.3).
- Non-contributory X25519 handled differently per implementation: rejected everywhere, shared vector (3.1).
- Padding a large streamed body inside one final record: padding-only records (3.1).
- Empty progress frames skewing the bandwidth test: zero-length chunks skipped (3.1).
- New LiveKit instances need forwarded ports: owner router step, own TURN hostname, off-LAN check (3.6).
- Client floor set before the release is installable: wait for every channel (5).
- cs2-1v1 bot and its socket proxy: added to the root-equivalent row (1).

Round 17 (6 findings; five reviewers found nothing material):

- Web sessions exposing native members' shared content and web admins' powers: native claim scoped to content no web session can read; owner decision names the spillover and the DNS-only web hostname option (1, 9).
- 24-hour session cap hitting non-replayable requests: absolute expiry in the hello, background re-handshake before the cap, sockets closed at the cap (3.1).
- Outer status and `Retry-After` leaking sign-in outcomes: every sealed outer response is `200` (3.1).
- Long-cached planted entry points outliving worker eviction: daily `Clear-Site-Data: "cache"`, residual stated (3.4).
- Client floor is member-visible: owner decision, with staying at `offered` as the alternative (9).
- Restore key check needs NaCl: a server subcommand (3.9).

Round 18 (5 findings; three reviewers found nothing material):

- The round 17 daily `Clear-Site-Data: "cache"` was unbuildable per context, would force a full cold web download, and a deliberate plant survives it: removed; a planted entry point is a stated residual and a reason for the DNS-only web hostname option; the worker refreshes only unversioned entry points (3.4, 1, 9).
- Web refresh handshakes closing the live WebSocket every 15 minutes: they never retire the socket's session (3.3).
- `restore_plan` and `restore_lib` missing from the per-blob column readers: added, full restore in the test (3.8).

Round 19 (4 findings; five reviewers found nothing material):

- A DNS-only hostname in a Cloudflare-hosted zone does not stop an active Cloudflare: the web option now needs a zone outside Cloudflare's DNS with a CAA record and CT monitoring, and 1c states the same limit (9, 6).
- Module data stores missing from at-rest scope: joined to 3b, stated as plaintext until then (3.8).
- One long-lived request key: per-request salted keys, mirroring responses (3.1).
- Held-delivery bookkeeping unbuildable as stated: a one-second bucket ring (3.1).

Round 20 (6 findings; five reviewers found nothing material):

- The relay cannot rotate a key without breaking every bound device token: a relay release adds in-place rotation keeping the key id; verified with pre-rotation devices and zero forbidden sends (3.10).
- Versioned worker paths would wipe storage on update: one unversioned path, matched in both forms (3.4).
- macOS release builds lack the loopback entitlement: macOS deferred until distributed (3.4).
- Plain-peer exemption versus proxy-like refusal: order defined, overlap warning (5).
- Cloudflare ranges going stale: ranges refreshed by a timer (3.6; Authenticated Origin Pulls were proposed here and withdrawn in round 21).
- Docker subnets drifting under the output rule: pinned and checked (3.6).

Round 21 (3 findings; five reviewers, the adversarial one included, found nothing material):

- Authenticated Origin Pulls would break the LAN direct route and the bots, which share the hostname and SNI: withdrawn; the refreshed IP allowlist is the origin control (3.6).
- Web video peak memory under sealing: decrypted per record into Blob parts, with a memory check (3.4).
- Phase 4 platform coverage: web browsers and the desktop fork added to the spike exit criteria (3.5).

Round 22 (confirmation; no material issues from any reviewer, four minor points folded in):

- `/invite` landing page CSP keeps Cloudflare's injected script away from the fragment (3.2).
- `ReceiptTiming` named as a code change (3.1).
- Stale "stronger option" line about Authenticated Origin Pulls removed (3.6).
- `open_blob` retries once across the sweep's rename (3.8).
