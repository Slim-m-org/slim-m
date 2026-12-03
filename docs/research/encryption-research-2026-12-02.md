# Encryption plan for slim-m

Date: 2026-12-02.
Status: research pass. Section 1 (what exists today, hop by hop) is the fact base for `sealed-transport-plan-2026-12.md`. Sections 2 to 5 (gaps and an end-to-end encryption plan) are superseded: on 2026-12-02 the owner chose encryption that the server can still read ("I'm the server, I have to decode the traffic anyway"), so the plan that will be built is `sealed-transport-plan-2026-12.md`.
Scope: the owner's ask, "plan encryption work so our calls and chats and everything in between is safely communicated between client and server".

## Summary

Every hop a member's device makes today is encrypted: REST and WebSocket go over TLS terminated by Caddy (or Traefik), call media is DTLS-SRTP, and push payloads are sealed to a per-device X25519 key.
The weak points are elsewhere: who terminates TLS, what travels in clear inside the host, what sits unencrypted on disk and in backups, and what the server process can read.
The server is inside the content trust boundary by design (decision 0001), so today the operator, anyone who compromises the server, and anyone who terminates TLS in front of it can read every message, attachment and transcript, and can hear every call.
Phase 1 closes the gaps that need no product change.
Phases 2 to 4 add opt-in end-to-end encryption, calls first, then DMs and group DMs, and accept named, product-visible losses in those conversations only.

## 1. What exists today, hop by hop

### 1.1 Client to server: REST and WebSocket

- The server speaks plain HTTP only; it binds `0.0.0.0:8080` (`crates/slimm-server/src/config.rs`, `default_bind_address`) and has no TLS code and no notion of the request scheme.
- TLS is the reverse proxy's job.
  The self-host example puts Caddy on 80/443 with automatic Let's Encrypt and `Strict-Transport-Security "max-age=31536000"` (no `includeSubDomains`, no `preload`) in `deploy/Caddyfile`.
  The server container only `expose`s 8080, so in the compose stack it is not reachable from outside.
- Production does not use the example Caddy: a shared Traefik v3 terminates TLS on the host, and the public hostname is proxied by Cloudflare, so Cloudflare terminates TLS first and sees every request in clear (passwords, refresh tokens, messages, attachments, WebSocket frames).
  Native clients on the LAN bypass Cloudflare through `SLIMM_DIRECT_ADDRESSES` with TLS against the real hostname (`client/packages/api/lib/src/direct_route_io.dart`); the web client and off-LAN clients do not.
- WebSocket auth is a one-shot ticket minted over REST and sent in the first frame, never in the URL (`crates/slimm-server/src/http/ws.rs`), so tokens do not land in proxy access logs.
- The client refuses plain http for public addresses and allows it only for loopback, private ranges and `.local` (`client/packages/app/lib/src/server_scheme_policy.dart`).
- There is no certificate pinning; the client uses the OS trust store (plus fetched Windows roots, `root_fetching_http_client.dart`).
- Server identity: an Ed25519 keypair (`crates/slimm-server/src/identity.rs`, migration `0010_server_identity.sql`), pinned silently on first connect and spelled as five words on change (decision 0112), with a fresh-challenge proof at `POST /identity/proof` (`http/identity_proof.rs`).
  The proof is not bound to the TLS channel, so a relaying machine-in-the-middle with a CA-valid certificate (or any TLS terminator, including Cloudflare) passes it.
  `docs/research/security-review.md` finding C1 says this, and `identity.rs` states it honestly.
- Web client sign-in: the refresh token is now an `HttpOnly; Secure; SameSite=Strict` `__Host-` cookie (decision 0141, `http/auth/web_session.rs`), the access token is memory only.
  The web image's CSP (`docker/web-security-headers.conf`) allows `connect-src https: wss:` plus `http://localhost:*` and `ws://localhost:*`; the web nginx (`docker/web-nginx.conf`) sets no HSTS of its own and relies on the fronting proxy.

### 1.2 Client to LiveKit: calls, video, screen share

- Media is DTLS-SRTP, always; WebRTC has no unencrypted mode.
  It is encrypted only to the SFU: LiveKit decrypts every packet to route it, so the operator and anyone who owns the LiveKit container can record any call.
  Every call, including 1:1 DM calls, goes through the SFU; there is no peer-to-peer path, so the old research claim that "1:1 calls stay peer-to-peer, effectively end-to-end" (`docs/research/security.md`) is not true of the shipped product.
- Signalling is `wss://LIVEKIT_DOMAIN` through Caddy (`deploy/caddy-voice/livekit.caddy`) to `livekit:7880`.
- The client refuses a `ws://` SFU URL on a public host (`client/packages/app/lib/src/features/voice/providers/voice_sfu_security.dart`); the server does not validate `SLIMM_LIVEKIT_URL` at all (`Config::livekit_settings` checks only presence and secret length).
- TURN: the compose file enables TURN on UDP 3478 only (`docker-compose.voice.yml`); TURN/TLS on 443 is recommended in docs but off by default (owner decision 2026-11-16), and the ICE/TCP fallback on 7881 stays.
  TURN/TLS does not change media confidentiality (DTLS-SRTP runs inside it either way); it hides that the traffic is WebRTC and gets through UDP-blocking networks.
- No LiveKit E2EE (insertable streams / frame encryption) is used anywhere in `client/packages/rtc`; `livekit_client` 2.13.1 and the `flutter_webrtc` fork (decision 0078) ship the `FrameCryptor` / `E2EEOptions` API, unused.

### 1.3 Inside the host

| Hop | Transport | What crosses it | Auth |
| --- | --- | --- | --- |
| Caddy to server | `http://server:8080` | everything, in clear | none (network position) |
| Caddy to LiveKit | `http://livekit:7880` | signalling, join JWTs | JWT |
| Server to LiveKit API | `SLIMM_LIVEKIT_SERVICE_URL=http://livekit:7880` | room admin calls | JWT signed with the API secret |
| LiveKit to server webhook | `http://server:8080/voice/webhook` | participant events | signed with the API key |
| Server to listener | `SLIMM_LISTENER_URL=ws://listener:9400` | control frames, LiveKit join tokens, voice-message audio for one-shot transcription, transcript text, TTS text | bearer `SLIMM_LISTENER_SECRET`, compared in constant time (`crates/slimm-listener/src/control.rs`) |
| Listener to LiveKit | `ws://livekit:7880` then DTLS-SRTP | call audio of consenting speakers | LiveKit token |
| Supervisor and connectors to server | `http://server:8080` (`docker-compose.connectors.yml`) | connector API calls | `SLIMM_SUPERVISOR_SECRET` |

- `crates/slimm-server/src/sidecar_url.rs` already refuses `http://` and `ws://` to a public host for the listener, push relay and code runner, and allows clear text only for loopback and private ranges.
- All compose services share the default project network; there is no `internal: true` network separating the data plane from anything that has egress.
- In production the listener sits on the shared `traefik_proxy` network with other projects (`SLIMM_LISTENER_URL=ws://slim-m-listener:9400`), so any container on that network can sniff or reach those hops.

### 1.4 Push

- The server seals each notification with `crypto_box` sealed boxes to the device's X25519 `push_public_key` (`crates/slimm-server/src/push/sealing.rs`, `devices.push_public_key` from migration 0002).
- What leaves for the relay (`push/relay.rs`, `RelayMessage`): `platform`, the device's push `token`, a coarse `kind`, and the ciphertext, over a URL that must be `https://` unless private (`push.rs`), with a bearer `SLIMM_PUSH_RELAY_KEY`.
- Preview text (sender, channel, truncated body) is inside the sealed box and on by default (decision 0054); the relay, APNs and FCM see only ciphertext, `kind`, token and timing.
- Residual metadata: who gets pushed when, and `kind` (message, mention, call); a compromised relay can fabricate `kind=call` wakes (security review, finding on cleartext `kind`).
- The relay is a separate repo (`slim-m-relay`); its APNs/FCM payload shape should be re-verified there (the 2026-07 review found an older relay putting `title`/`body` in an FCM `notification` block).

### 1.5 At rest on the server

- SQLite (`/data/slimm.db`, WAL) holds every message, edit, reaction, poll, thread, canvas op, transcript (`voice_transcripts`), attachment text extraction (`attachment_text`), and the FTS5 index, all in clear.
- Pre-wired columns exist but are never set: `messages.is_encrypted` (always 0), `attachments.is_encrypted` and `key_version` (written 0 explicitly, `store/attachments.rs`, `store/attachment_originals.rs`), `canvas_objects.is_encrypted`.
  FTS triggers, attachment text extraction, transcript search and voice-message transcription already skip `is_encrypted = 1` rows (migration 0002 triggers, `store/messages/message_search.rs`, `store/attachment_text.rs`, decision 0119).
- Attachment blobs live under `/data/media`, content-addressed by sha256, unencrypted.
  `docs/STRATEGY.md` says they are "encrypted at rest under a server-held key"; that was never built.
- The data key (`crates/slimm-server/src/data_key.rs`): XSalsa20-Poly1305, from `SLIMM_DATA_KEY` or `/data/slimm-data.key` (mode 0600) beside the database.
  It seals only TOTP secrets (`store/totp.rs`) and module secret settings (`store/modules/module_settings.rs`).
  In the compose default the key file lives in the same `slimm_data` volume as the database, so a volume snapshot carries both.
- The server identity seed is stored raw in the database and roots the module caller-id and link-preview token MAC keys (`identity.rs` doc comment), so a database copy can forge those MACs and impersonate the server identity proof.
- Password hashes are Argon2id, refresh tokens and reset codes are stored hashed.
- Backups: the nightly `backup` profile (`scripts/backup-nightly.py`) copies the database, `/data/media` and modules into a plain directory, unencrypted; the Litestream sidecar (`deploy/litestream/litestream.yml`, Litestream 0.3.14) streams the database to S3 unencrypted.
  Neither carries `slimm-data.key` or `.env` (documented in `docs/OPERATING.md`), which is correct.

### 1.6 At rest on devices

- The local drift database is encrypted with SQLite3 Multiple Ciphers, key in the OS keystore (decision 0042).
- On the web the same key and the account list sit in flutter_secure_storage's browser backend, AES-GCM under a key that is itself in `localStorage`, which is obfuscation, not secrecy (`docs/internals.md`).
- The push private key is kept in device secure storage.

### 1.7 Third-party egress

- Link previews: off by default (`SLIMM_LINK_PREVIEWS=false`), fetched server-side behind an SSRF guard, so the fetched site sees the server, not the viewer (decision 0019).
- GIF search goes through the server to the configured provider; the search text leaves the deployment.
- YouTube and Spotify embeds load client-side from the third party, click-to-play.
- Discord and Steam linking talk to those services with operator-held secrets.
- Module outbound requests go through the mediated host; a stored secret header is never sent over plain http by accident (decision 0023).

### 1.8 What "E2EE DM infrastructure is pre-wired" actually means

What exists:

- The `is_encrypted` columns above and the FTS/extraction/transcription filters that respect them.
- A per-device X25519 key, used only for push.
- Explicit group DM membership with `joined_at` and `added_by`, and membership changes as their own events (decision 0095), which is the hook a group key rotation needs.
- Per-channel monotonic `seq`, which gives the total order an MLS delivery service needs for commits.

What does not exist, despite older docs saying "per-user and per-device identity keys pre-wired":

- No per-user or per-device identity signing key, no key directory endpoint, no cross-signing, no key packages, no wire field for ciphertext, no client crypto beyond the push key and the identity-proof check.
- `messages.content` is `TEXT`; ciphertext would have to be encoded into it.

## 2. Gaps

Ordered by how much they expose and how likely they are.

1. **The TLS terminator reads everything, and pinning cannot notice.**
   In production that terminator is Cloudflare, a third party outside the operator's control, on every web and off-LAN request.
   For any self-host, a tunnel (Cloudflare Tunnel, Tailscale Funnel), a CDN, or an attacker with a mis-issued certificate gets the same view, and the five-word identity proof passes because it is not channel-bound.
2. **Nothing on the server's disk or in its backups is encrypted except TOTP and module secrets.**
   Messages, transcripts, attachment bytes, attachment text, canvas, and the FTS index are plaintext in `/data`, in the nightly backup directory and in the Litestream S3 bucket.
   The docs claim attachment encryption that was never built.
   A stolen backup or bucket credential is the whole history.
3. **Internal hops are clear text on a shared network.**
   Server to listener carries LiveKit join tokens, voice-message audio and transcripts over `ws://`; in production that runs on the shared `traefik_proxy` network.
   Proxy to server carries every credential in clear on the compose network.
   This is acceptable only while the network is private to this deployment, and nothing enforces that.
4. **A misconfigured self-host can run without TLS and nothing says so.**
   The server never knows whether a request came over https, never sets HSTS itself, and does not validate `SLIMM_LIVEKIT_URL`.
   A binary or custom-proxy deployment that forwards plain http from the internet (or publishes 8080) works silently; only the client's public-address rule stands in the way, and older or third-party clients (bots, scripts, `slimbots`) do not have it.
5. **The SFU, the listener and the server process hear and read everything.**
   Calls are not end-to-end encrypted, 1:1 calls included, and server-side transcription is a feature built on that.
   This is the stated v1 trust model, but the owner's ask ("calls and chats ... safely communicated") reads more naturally as wanting a mode where the server cannot listen.

Smaller items:

- The identity seed is raw in the database, so a database copy lets an attacker pass the identity proof and forge caller-id and preview-token MACs.
- The data key file sits in the same volume as the database by default.
- HSTS lacks `includeSubDomains`; there is no CAA record or certificate-transparency monitoring guidance.
- The web CSP keeps `http://localhost` and `ws://localhost` in production builds.
- Push `kind` is clear text, so a compromised relay can fake call rings.
- The web client's local database key is effectively in clear in `localStorage`.

## 3. Phased plan

Effort: S is under a day, M is a few days, L is a week or more.
Risk is the chance of breaking a working deployment or a release.
Every phase ends with a decision record (next free number under `docs/decisions/`) and doc corrections; server work follows the usual gates (`openapi.yaml`, `.sqlx`, migration lockfile, file budget).

### Phase 0: say what is true (S, no risk)

- Correct `docs/STRATEGY.md` (attachment encryption at rest, "per-user and per-device keys pre-wired"), `docs/research/security.md` (1:1 calls P2P) and `docs/PRODUCT.md` so they describe the shipped product.
- Add an "Encryption today" section to `docs/OPERATING.md` and `deploy/README.md`: what each hop protects, that the TLS terminator and the operator can read content, and that a CDN or tunnel in front is a party who can read everything.
- Verify: a reviewer can map every claim to a file path in section 1 of this plan.

### Phase 1: harden transport and at-rest, no product change

#### 1.1 Make the server refuse clear text from the internet (M, medium risk)

- Add a transport guard middleware (new `crates/slimm-server/src/http/transport_guard.rs`, wired in `http.rs`) that classifies each request by the peer address and, for a trusted proxy hop (`SLIMM_TRUSTED_PROXIES` / `SLIMM_TRUST_PROXY_HOPS`, already parsed), `X-Forwarded-Proto`.
- A request that arrived over plain http from a public address is refused on every route except `/healthz`, with a clear error, and the server logs a loud startup and first-hit warning.
- Loopback and private-range peers keep plain http, matching the client rule and `sidecar_url`.
- Add an explicit escape hatch `SLIMM_ALLOW_PUBLIC_HTTP=1` for exotic setups, logged at every start.
- Send `Strict-Transport-Security` from the server itself on https requests, so a deployment behind a different proxy still gets it.
- Risk: a proxy that does not send `X-Forwarded-Proto` (some tunnels) would be refused; mitigate by treating "behind a trusted proxy with no header" as a warning for one release, then refusing.
- Verify: integration tests in `crates/slimm-server/tests` for public-http refused, private-http allowed, proxied-https allowed; `curl -H 'X-Forwarded-Proto: http'` from a public test address answers the refusal; the e2e stack (`scripts/e2e.sh`) stays green.

#### 1.2 Validate every URL the server hands out or dials (S, low risk)

- Run `SLIMM_LIVEKIT_URL` and `SLIMM_LISTENER_LIVEKIT_URL` through `sidecar_url::validate` in `Config::livekit_settings` / `listener_settings` (`crates/slimm-server/src/config.rs`), and `SLIMM_LIVEKIT_SERVICE_URL` the same way.
- Verify: unit tests in `config/tests.rs` beside `blank_sidecar_urls_read_as_unset_and_real_ones_survive`.

#### 1.3 Proxy and header hardening (S, low risk)

- `deploy/Caddyfile` and `deploy/caddy-voice/livekit.caddy`: keep HSTS, document `includeSubDomains` as an opt-in, set `protocols tls1.2 tls1.3` explicitly, and add the same HSTS to the LiveKit site.
- Add CAA-record and certificate-transparency monitoring (crt.sh or a CT watch service) guidance to `deploy/README.md`, which is the practical defence against a mis-issued certificate.
- Build the production CSP in `docker/web-security-headers.conf` without the `http://localhost` and `ws://localhost` sources, keeping them only in a dev variant.
- Verify: `testssl.sh` or `sslyze` against a staging deploy shows TLS 1.2+ only and HSTS on both hostnames; the web build still signs in against prod and against a LAN https server.

#### 1.4 Isolate internal hops (S to M, low risk)

- `docker-compose.yml`, `docker-compose.voice.yml`, `docker-compose.connectors.yml`: put server, listener, LiveKit API, supervisor and backup on a dedicated `internal: true` network, and give Caddy a second network to reach the server; only Caddy and LiveKit media ports touch the outside.
- Production: move `slim-m-listener` off `traefik_proxy` onto a private network shared only with the server and LiveKit.
- Keep clear text on that private network; add wss/TLS only when the listener or code runner is on another host, which `sidecar_url` already requires.
  Mutual TLS between containers on one host buys little over network isolation and adds certificate operations every self-hoster must run.
- Rotate `SLIMM_LISTENER_SECRET` and `SLIMM_SUPERVISOR_SECRET` once the network moves, since they have crossed a shared network.
- Verify: `docker network inspect` shows the listener reachable only from server and LiveKit; a throwaway container on `traefik_proxy` cannot connect to `listener:9400`; voice, transcripts and `/tts` still work in the e2e harness.

#### 1.5 Decide who terminates TLS in production (S, owner decision)

- Options for the public hostname: (a) switch the API and web hostnames to DNS-only and add a DDNS job on the host (fixes the 522-on-IP-change problem too), (b) keep Cloudflare and state plainly that Cloudflare can read all traffic, (c) Cloudflare Spectrum or another TCP passthrough (paid).
- Recommendation: (a), because the product's own security story is "your server, your data", and Cloudflare in the TLS path contradicts it for the official instance.
- Verify: `curl -v https://slim.npc-server.top` shows the Let's Encrypt certificate served by Traefik, not a Cloudflare edge certificate.

#### 1.6 Encrypt attachment blobs at rest (L, medium risk)

- Encrypt each blob under a per-blob key with XChaCha20-Poly1305 in a chunked STREAM construction (64 KiB segments), so HTTP range requests (`http/attachment_range.rs`) decrypt only the segments they touch.
- Wrap the per-blob key with a subkey derived from the data key (HKDF, context `attachments`), store the wrapped key and nonce prefix with `key_version` on the `attachments` row, and set `is_encrypted = 1` only for this server-side meaning after renaming the concept in a new column (for example `at_rest_sealed`) so `is_encrypted` stays reserved for E2EE.
- Content addressing stays on the plaintext sha256, so dedup keeps working; the on-disk filename becomes an HMAC of the hash so the directory listing does not reveal known-file hashes.
- A background sweep migrates existing blobs, newest first, resumable, like the attachment text sweep.
- Touches `crates/slimm-server/src/media/`, `store/attachments.rs`, `store/attachment_originals.rs`, `http/attachments.rs`, `http/attachment_range.rs`, `http/attachment_preview.rs`, `attachment_text/`, `canvas_render`, export (`store/export_*`), `blobs.rs`, the backup and restore scripts, and a new migration (run `scripts/lock-migrations.py`).
- Cost: one AEAD pass per read; measure on the shipped musl build (memory note: glibc dev builds hid a 3x gap).
- Risk: losing the data key now loses every attachment, so this lands only after 1.8 makes key backup a first-class step.
- Verify: integration tests for upload, full and ranged download, preview, export and orphan sweep on sealed blobs; `strings` over `/data/media` finds no plaintext of a test file; a restore drill with and without the key.

#### 1.7 Database at rest (M spike, then M or L)

- Two options.
  (a) Operator-side volume encryption (LUKS, fscrypt, or encrypted cloud volumes), documented, no code.
  (b) SQLCipher-compatible encryption in the server through sqlite3mc or `libsqlite3-sys` with a cipher build, keyed from the data key.
- (b) changes WAL behaviour, Litestream replication (Litestream copies pages verbatim, so encrypted pages replicate, but `litestream restore` and the verify step need the key), the `.sqlx` offline workflow (`sqlx-cli` needs the cipher build), `VACUUM INTO` backups, and performance; it also does not protect against a live-server compromise, which is the main threat once backups are encrypted (1.8).
- Recommendation: do (a) now as documentation, and run a one-day spike on (b) measuring write latency and Litestream restore before committing.
  Field-level encryption of `messages.content` is rejected, because FTS and every query over content would break for the same protection.
- Verify for (b) if adopted: migration suite and nextest green on the cipher build; Litestream restore drill; perf budget in `perf/` holds.

#### 1.8 Encrypt backups and separate the key (M, low risk)

- `scripts/backup-nightly.py` and `restore.py`: encrypt each archive to an operator-supplied age recipient (`SLIMM_BACKUP_AGE_RECIPIENT`), refusing to run unencrypted unless `SLIMM_BACKUP_PLAINTEXT=1`; the verify step decrypts with an identity the operator mounts read-only only for the drill, or verifies the ciphertext checksum plus a test decrypt when the identity is present.
- `deploy/litestream/litestream.yml`: enable Litestream 0.3's age encryption (`age: recipients/identities` on the replica), so the S3 bucket holds ciphertext.
- Default the data key out of the data volume: recommend `SLIMM_DATA_KEY` from a Docker secret or `.env`, keep the file fallback for existing installs, and make the admin Storage screen warn when the key file is in the same volume as the database.
- Verify: a restore drill from an encrypted nightly archive and from the encrypted Litestream replica onto a clean host; `aws s3 cp` of a replica segment shows age ciphertext.

#### 1.9 Seal the identity seed (S to M, medium risk)

- Seal the identity seed with the data key (`identity.rs`, migration 0010 row) so a database copy cannot pass the identity proof or forge caller-id and link-preview tokens.
- Losing the data key would then change the server identity, and every client would show the changed-identity warning; that is the honest outcome for a server that lost its secrets, but it needs to be written into the restore docs.
- Verify: a server started with the database but a different key refuses to start (same rule as sealed TOTP, `DataKey::load_guarded`), and the identity five words are unchanged across a normal restart.

#### 1.10 Bind the first connection where we can (S, low risk)

- Put the identity fingerprint (hash prefix) in invite links (`http/invites.rs`, `http/invite_page.rs`, client invite parsing), so a member who joins by link verifies the server on first connect rather than trusting it.
- This does not defeat a relaying TLS terminator (gap 1); only E2EE does, and the docs should say so.
- Certificate pinning is not recommended: Let's Encrypt rotates keys, self-hosters change proxies and tunnels, and a wrong pin bricks every client with no server-side recovery.
  CAA and CT monitoring (1.3) cover the mis-issuance case at far lower risk.
- Verify: a client given an invite with a mismatching fingerprint shows the changed-server warning before sign-in.

#### 1.11 Push minimisation (S, low risk)

- Keep sealed previews on (decision 0054).
- Re-check `slim-m-relay` sends data-only FCM and a generic APNs alert with `mutable-content`, and add a contract test on the server side that the relay-bound body has only `platform`, `token`, `kind`, `payload` (one exists in spirit in `push/envelope.rs`; make it assert the full key set).
- Optionally collapse `kind` to two values (`alert`, `voip`), moving the finer kind inside the sealed box, so a compromised relay learns less and cannot target call rings specifically.
- Verify: relay logs on staging show only ciphertext and the coarse kind; iOS NSE and Android handler still render previews.

#### 1.12 Web client local key (S, low risk)

- Generate the web local-database key as a non-extractable WebCrypto `AES-GCM` key stored in IndexedDB, instead of an AES key in `localStorage`; script on the origin can still use it but cannot export it.
- Verify: a web sign-in survives reload; the raw key is not visible in `localStorage`.

Phase 1 total: roughly three to four weeks of focused work, most of it in 1.6 and 1.8.

### Phase 2: device identity keys (foundation for E2EE) (L, medium risk)

Nothing end-to-end can be built until devices have identity keys the server cannot forge.

- Each device generates an Ed25519 signing key and an X25519 key (or an MLS credential, see Phase 4) in secure storage (`client/packages/platform`), separate from the push key.
- A user-level identity key cross-signs devices; adding a device requires approval from an existing device or the user's recovery secret (Matrix-style cross-signing), so the server cannot silently add a device.
- Server: a key directory (`crates/slimm-server/src/http/keys.rs`, `store/keys.rs`, new migration for `device_keys` and `user_identity_keys`, routes in `schema/openapi.yaml`, client binding in `client/packages/api`).
  The server stores and serves public keys only.
- Safety numbers: a per-pair comparison string (reuse the five-word BIP39 encoding from decision 0112) and a visible "security key changed" notice in a DM when a peer's identity changes.
- Admin reset codes reset the password, not the identity key; a reset that cannot reach an old device creates a new identity, and peers see the change notice.
- Verify: integration tests that the server cannot add a device to a user's verified set without a signature; client tests for cross-signing and the change notice.

### Phase 3: opt-in end-to-end encrypted calls (L, medium to high risk)

Calls first, because the owner named them and they lose less than messages (no history, search or retention to break).

- Use LiveKit E2EE: `E2EEOptions` with a per-participant key provider in `livekit_client`, backed by `FrameCryptor` in the `flutter_webrtc` fork.
  Add it as a collaborator class with a narrow host (`client/packages/rtc/lib/src/voice_e2ee.dart`, built in `voice_session_core.dart`), never a mixin, per the code map.
- Key distribution: each participant generates a frame key per call and sends it to every other participant's device key, sealed and signed (Phase 2 keys), over the existing ephemeral WebSocket signal path; rotate on every join and leave, and ratchet forward periodically.
  Later, with Phase 4, derive frame keys from the group DM's MLS exporter secret instead.
- Scope: 1:1 and group DM calls first, as a per-call toggle that defaults on in DMs once stable; then an "encrypted" flag on a voice channel that an admin sets.
- Server: `http/voice.rs` marks the room encrypted, the server refuses to dispatch the listener, `/tts`, call-audio modules and voice commands into it (`call_audio/`, `tts/`), and the client shows a lock in the call header.
- Verify: an e2e scenario (`scripts/e2e.sh`) where two browsers talk in an encrypted call and a third LiveKit subscriber with a valid server-minted token receives only undecodable frames; a mid-call join and leave rotates keys; screen share and camera both decrypt.
- Risks: E2EE on Linux, Windows and web through the fork must be tested on each target (the fork pins a specific flutter_webrtc line, decision 0078); simulcast and SVC interact with frame encryption; CPU on low-end phones; LiveKit's data channel and our call chat are not covered by frame encryption, so call chat in an encrypted call must be encrypted at the application layer or disabled.

### Phase 4: opt-in end-to-end encrypted DMs and group DMs (L, high risk)

- Protocol: MLS (RFC 9420) through OpenMLS, compiled into the client with flutter_rust_bridge, rather than a Dart reimplementation; MLS handles group DMs (up to 10 members, owner decision 2026-10-31) and multi-device natively, and the server's per-channel `seq` gives the ordered delivery service MLS commits need.
  Signal's double ratchet plus sender keys is the alternative; it is better proven for 1:1 but makes groups and multi-device harder, and the existing pre-wiring (explicit membership events, `added_by`) maps onto MLS commits directly.
- Server: KeyPackage upload and claim endpoints, commit and welcome fan-out over the durable hub, and ciphertext stored in `messages.content` with `is_encrypted = 1` (FTS and extraction already skip it).
  Attachments: the sender encrypts the file with a random key carried inside the MLS message; the server stores opaque bytes with `attachments.is_encrypted = 1`.
- Client: decrypt into the encrypted local drift database (decision 0042); search runs locally over FTS5 in that database.
- Verify: integration tests that the server store never sees plaintext for an encrypted DM (grep the database after a scripted conversation); multi-device add and remove; a new device sees only messages after it joined unless history backup is on.

## 4. What end-to-end encryption breaks, and what to do about each

These apply only inside an encrypted call or conversation; public channels stay as they are.

| Feature | What breaks | Recommendation |
| --- | --- | --- |
| Call transcription, call-audio modules (listener, decision 0105/0113) | The listener joins as a participant and would receive only ciphertext | Encrypted calls exclude the listener; the UI says transcripts are off; on-device whisper is a later option, not part of this plan |
| Voice commands and `/tts` (decision 0142) | TTS participant cannot publish encrypted frames without a key; server cannot hear commands | Disable in encrypted calls; a later client-side TTS could join with a key the participants grant |
| Voice-message transcription (decision 0119) | Server never sees the audio | Already pre-wired to skip encrypted messages; keep it that way |
| Server search, attachment text extraction, transcript search | Server has no plaintext | Already filtered by `is_encrypted`; add local search in the client over the encrypted local database |
| Link previews (decision 0019) | Server cannot see URLs | Off by default in encrypted conversations; an opt-in where the sender's client fetches through the server's preview proxy (revealing that one URL to the server) and embeds the card inside the ciphertext |
| Bots and modules (decisions 0028, 0090) | They cannot read encrypted content or events | A bot cannot be a member of an encrypted DM; module events in encrypted conversations carry metadata only; this is why E2EE stays out of channels |
| Moderation reports (decision 0015) | Moderators cannot read reported content | The reporter's client attaches the decrypted message; add message franking (sender commits an HMAC the server stores) so a report cannot be forged |
| Push previews (decision 0054) | Server cannot write the preview | Generic "New message" from the server; later the iOS NSE and Android handler decrypt with MLS state shared through the app group, which is real work on iOS |
| Multi-device | Each device needs keys; new devices miss history | MLS leaf per device, cross-signed (Phase 2); history for a new device only through an opt-in encrypted key backup |
| Account recovery by admin reset code | Admin can restore the account, not the keys; an admin reset could otherwise be used to add a device | Reset produces a new identity, peers see "security key changed"; an optional user-held recovery passphrase protects a key backup the server cannot open |
| Web client | No hardware keystore; the server serves the JavaScript, so a compromised server can ship code that exfiltrates keys | Ship E2EE on native clients first; on the web either exclude encrypted conversations or label them lower assurance, with keys as non-extractable WebCrypto keys in IndexedDB |
| Data exports (decision 0084) | Server export holds ciphertext | Export encrypted conversations from the client, not the server |
| Message retention, edits, reactions, pins, polls, threads | Retention still works on ciphertext; reactions and pins leak which message, not content | Encrypt edits and poll options inside MLS; accept reaction and pin metadata as visible |
| Canvas and canvas channels | Server-side rendering and merging need plaintext | Out of scope; canvas stays server-readable |

## 5. Recommendation

- Do Phase 0 and Phase 1 now; none of it changes what members see, and 1.1, 1.4, 1.5 and 1.8 close the largest real exposures (the TLS terminator, internal hops, unencrypted backups).
- Order inside Phase 1: 1.2, 1.3, 1.4, 1.5 (days), then 1.1 and 1.8, then 1.9, 1.10, 1.11, 1.12, then 1.6 once key backup is solid, then the 1.7 spike.
- Treat Phase 2 and Phase 3 as one project ("encrypted calls"), since key distribution is most of the work and calls are where the owner's ask is sharpest.
- Hold Phase 4 until Phase 3 has run on prod for a while; it is the largest change and costs the most product surface.
- Owner decisions needed: Cloudflare in the TLS path (1.5); whether encrypted calls default on in DMs; whether the web client takes part in E2EE; whether admins may mark voice channels encrypted (which turns off transcripts there).
