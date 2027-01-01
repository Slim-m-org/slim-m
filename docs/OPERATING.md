<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Operating a slim-m server

This is the reference for the person who runs a deployment.
[deploy/README.md](../deploy/README.md) is the walkthrough for standing one up, and this page covers what it does not: every setting, two-factor from the operator's side, module sources, webhooks, bots and updating.
When something is not working, [TROUBLESHOOTING.md](TROUBLESHOOTING.md) is organised by symptom.

## Every server setting

The server reads `SLIMM_`-prefixed environment variables (`crates/slimm-server/src/config.rs`), plus three more read elsewhere.
There are two example files and they are for different things.
The root `.env.example` is for the server binary run directly.
`deploy/.env.example` is for the compose deployment, which sets only some of the server's variables and a few of its own (`SLIMM_API_DOMAIN`, `SLIMM_VERSION`, `ACME_EMAIL`, the `LIVEKIT_*` and `LITESTREAM_*` values) that the server never reads.

The last column says whether `docker-compose.yml` (plus `docker-compose.voice.yml` for voice) passes the variable into the server container.
A variable marked "no" is not dropped by the server, but a `.env` value does nothing for it under compose.
To set one of those you need a compose override file that adds it to the `server` service's `environment`.

| Variable | Default | What it does | Compose passes it |
| --- | --- | --- | --- |
| `SLIMM_PORT` | `8080` | TCP port for HTTP and WebSocket. | no, the image sets 8080 |
| `SLIMM_BIND_ADDRESS` | `0.0.0.0` | Address HTTP and WebSocket bind to. Narrow it to `127.0.0.1` for a server only a local process should reach. | no |
| `SLIMM_DATABASE_PATH` | `data/slimm.db` | The SQLite file. | no, the image sets `/data/slimm.db` |
| `SQLITE_TMPDIR` | unset, `sqlite-tmp` beside the database | Where SQLite sorts what does not fit in memory, above all when an update builds an index. Emptied at start unless you set a folder of your own. Its files are parts of the database, encrypted when the database is, and are removed as soon as they are opened. | no |
| `SLIMM_DATA_KEY_ALLOW_NEW` | unset | Set to `1` to let a server with sealed secrets and a key that cannot open them start with a fresh key and a new identity. Only after every factor was cleared; see [The data key](#the-data-key). | yes |
| `SLIMM_DATA_KEY` | unset | Base64 of 32 random bytes: the data key. Unset, the server reads `SLIMM_DATA_KEY_FILE`, then `slimm-data.key` beside the database, created on first start with mode 0600. See [The data key](#the-data-key). | yes |
| `SLIMM_DATA_KEY_FILE` | unset | Path of a file holding that key, for Docker secrets under `/run/secrets`. A path that cannot be read stops the start. See [The data key](#the-data-key). | yes |
| `SLIMM_DATA_KEY_FD` | unset | Number (3 or higher) of an open descriptor the server inherits and reads the key from once, for a host that hands keys over without a file. Set alone, without the two above. See [Encrypting the database](#encrypting-the-database). | no |
| `SLIMM_DATABASE_SEALING` | `off` | `on` encrypts the database and the module databases: a new one from the start, an existing one at the next start. Needs the data key in a file outside the data volume, or handed over; never in `SLIMM_DATA_KEY`. See [Encrypting the database](#encrypting-the-database). | yes |
| `SLIMM_KEEP_DB_COPIES` | unset | Set to `1` to seal the server identity although old `slimm.db.*` copies sit in the data directory. See [The data key](#the-data-key). | yes |
| `SLIMM_ATTACHMENTS_DIR` | `data/media` | Where attachment and avatar bytes live, beside the database. | no, the image sets `/data/media` |
| `SLIMM_MODULES_DIR` | a `modules` directory beside the database | One small SQLite file per installed module that keeps structured data, named `<module id>.db`. Created on first use, owner-only. Uninstalling keeps a module's file unless you ask to delete its data. | no, the image keeps it in `/data/modules` |
| `SLIMM_ATTACHMENT_MAX_BYTES` | `1073741824` (1 GiB) | Largest single upload. Over it is a 413. | yes |
| `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES` | unset, no ceiling | Most bytes held in attachments and custom emoji together. Over it is a 507. Avatars are outside it. | yes, example sets 2 GiB |
| `SLIMM_MIN_FREE_DISK_BYTES` | unset, the larger of 2 GiB and 2% of the media volume | Free space uploads must leave on the media volume. Under it a new upload is a 507, so a full disk never stops the database writing. `0` turns it off. | no |
| `SLIMM_BLOB_SEALING` | `false` | Seal attachments, kept originals, previews, profile pictures and export archives at rest under the data key. Waits until the key is recoverable. See [Sealing attachments at rest](#sealing-attachments-at-rest). | no |
| `SLIMM_BLOB_SWEEP_BYTES_PER_SEC` | `16777216` (16 MiB/s) | How fast the sweep that seals blobs stored before sealing was on may read. `0` lifts the limit. | no |
| `SLIMM_HASH_CONCURRENCY` | `4` | How many Argon2id password hashes run at once, about 19 MiB each while running. | yes |
| `SLIMM_LOG` | `info` | Log filter in tracing `EnvFilter` syntax: the floor every [server logging](#server-logs) mode adds to. | yes |
| `SLIMM_LOG_DIR` | a `logs` directory beside the database | Where the rotating log files go. | no, the image keeps them in `/data/logs` |
| `SLIMM_LOG_KEEP_DAYS` | `14` | A log file this many days old is deleted. | yes |
| `SLIMM_LOG_MAX_BYTES` | `268435456` (256 MiB) | Most bytes all log files hold together; the oldest goes first. `0` writes no files, stdout only. | yes |
| `SLIMM_TRUST_PROXY_HOPS` | `0` | How many reverse proxies in front of the server may be believed about a caller's address, for rate limiting. | yes, defaults to 1 for Caddy; 2 behind a CDN or tunnel that Caddy is told to trust, [deploy/README.md](../deploy/README.md#behind-a-cdn-or-a-tunnel) |
| `SLIMM_TRUSTED_PROXIES` | loopback and the private ranges | Comma-separated IPs or CIDRs of the peers whose `X-Forwarded-For` is believed at all; a `!` entry excludes a range, for example `!10.213.254.0/24`. A forwarded header from any other peer is ignored and the caller is keyed by its own address. A malformed entry stops startup. The connectors overlay excludes the connector egress network. | yes |
| `SLIMM_CORS_ALLOWED_ORIGINS` | unset, no CORS | Comma-separated browser origins allowed cross-origin. `*` and malformed entries stop startup. | yes |
| `SLIMM_MIN_CLIENT_VERSION` | unset, no floor | Oldest client version still served, as `X.Y.Z`. Older clients are stopped and offered an update. Empty is read as unset. | yes |
| `SLIMM_DIRECT_ADDRESSES` | unset | Comma-separated `host:port` where native clients on your own network reach the same TLS endpoint directly, for example `10.0.0.100:443`, so they skip Cloudflare or another proxy. Clients verify the certificate against the public hostname, and only dial a private or loopback IP literal on the server's own port. Served to signed-in clients at `GET /direct-route`, never in the unauthenticated `/version`. A LiveKit URL on a host beside the public one (for example `livekit.example.com` next to `chat.example.com`) and on the same port also connects there, when the proxy at that address holds a certificate for it. | yes |
| `SLIMM_MODULE_LAN_DENY` | unset | Comma-separated IPs or CIDRs (for example `10.0.0.50, 192.168.1.0/24`) that a module with the Private network approval may never reach. Always refused as well: this server's own addresses, every network the container is directly attached to (when it runs in a bridged container, whatever its range), the hosts in `SLIMM_DIRECT_ADDRESSES` and `SLIMM_DOCKER_HOST_ADDRESS`, and every docker bridge network it can see. The one exception is a public IPv6 address the server itself holds, which stays reachable until it is listed here. Malformed entries are logged and ignored. | yes |
| `SLIMM_OUTBOUND_ALLOW` | unset | Comma-separated IPs or CIDRs (for example `192.168.122.10, fd7a:115c:a1e0::53`) that a module with the Private network approval may reach even when they count as this server, its router, its container and VM networks or Tailscale's IPv6 range. An entry wins over `SLIMM_MODULE_LAN_DENY`. It opens nothing to link previews or to a module without that approval. Loopback, link-local, cloud metadata and the other reserved ranges, Tailscale's `100.64.0.0/10` included, stay refused. An entry that is malformed, wider than `/8` (IPv6: `/7`), does not start at its first address (`10.0.0.5/24`) or can never be opened is logged at startup and ignored. | yes |
| `SLIMM_LINK_PREVIEW_ALLOW` | unset | Comma-separated public IPs or CIDRs in this server's own IPv6 network that count as the open internet, for example a website on the same computer. Every member can make the server fetch from them with a link, and so can a module without the Private network approval, so name only what strangers may read too. Private addresses cannot be opened this way. Bad entries are logged at startup and ignored as above. | yes |
| `SLIMM_DOCKER_HOST_ADDRESS` | unset | Comma-separated LAN IPs of the machine running docker, for example `192.168.1.50`. A module with the Private network approval may never reach them. Set it when you do not set `SLIMM_DIRECT_ADDRESSES`. | yes |
| `SLIMM_CLAIM_TOKEN` | unset | While the server has no owner, registering needs this value; without it the answer is 403 `claim_token_required`. Make it long and random (`openssl rand -hex 16`) and open the web app as `https://<your address>/app/#claim=<value>` (leave out `/app` if the app sits at the root): the app sends it and takes it out of the address bar. Only the web app served from the server's own address reads it, so the first account cannot be made from the desktop or phone apps. The part after `#` never leaves the browser, so it is in no proxy log and no `Referer`. The older `?claim=` form is still read for one version, and a proxy may log that one. No effect once there is an owner. | yes |
| `SLIMM_SMTP_HOST` | unset | The mail server that sends the codes for new members (see [Mail](#mail)). Unset, the server sends no mail and offers no step that needs one. | yes |
| `SLIMM_SMTP_PORT` | by security | 587 for `starttls`, 465 for `tls`, 25 for `none`. | yes |
| `SLIMM_SMTP_SECURITY` | `starttls` | `starttls`, `tls`, or `none` for a mail server on the same machine. Both kinds of TLS check the certificate and never fall back to plain text. `none` with a password stops startup. | yes |
| `SLIMM_SMTP_USERNAME`, `SLIMM_SMTP_PASSWORD` | unset | The login at the mail server. Set both or neither. | yes |
| `SLIMM_SMTP_FROM` | unset | The address the mails come from, for example `space@example.org`, without a name. Needed with `SLIMM_SMTP_HOST`. | yes |
| `SLIMM_SPACE_NAME` | unset | The Space's name on a database nobody has registered on yet. It never changes a name that was already set, or any Space with an account. A name the settings page would refuse stops startup. | yes |
| `SLIMM_MANAGED` | unset | `1` says somebody else runs this machine. `/version` reports it, the app leaves out what the machine can carry and its hardware tips, and the low disk, backup and data key storage alerts are not raised. Any word other than `1`, `0`, `on`, `off`, `true` or `false` stops startup. | yes |
| `SLIMM_READ_ONLY` | unset | `1` lets everything be read and nothing changed. Signing in and out, password reset codes (issuing and using them), syncing, exporting, download links and deleting your own account keep working, and so does setting up a second factor while the Space requires one of administrators; every other change answers 403 `read_only`, from apps, bots and the socket alike. Retention and expiry keep deleting what was promised to go by a date (messages, attachments, call transcripts and history, idle trial accounts). Jobs that send or post (schedules, timers, polls ending, module events, alerts, waiting pushes, a Discord copy) rest until a start without it. Accepts the same words as `SLIMM_MANAGED`. | yes |
| `SLIMM_LINK_PREVIEWS` | `false` | Unfurl pasted links into preview cards. Makes the server fetch member-supplied URLs behind an SSRF guard (decision 0019). | yes |
| `SLIMM_GIF_PROVIDER` | unset | `tenor` or `klipy`. Set it with the key or neither. An unrecognised value stops startup. | yes |
| `SLIMM_GIF_API_KEY` | unset | Your key for that provider. | yes |
| `SLIMM_DISCORD_CLIENT_ID` | unset | The Discord application members link their accounts through. Set all three Discord variables or none; with none, there is no Discord link. | yes |
| `SLIMM_DISCORD_CLIENT_SECRET` | unset | That application's client secret. | yes |
| `SLIMM_DISCORD_REDIRECT_URI` | unset | The redirect registered with Discord: this server's public `/links/discord/callback`. | yes |
| `SLIMM_LINK_PORTAL` | unset | The https address of a sign-in portal that confirms who somebody is on Discord or Slack, for a server without an application of its own there ([portal.md](portal.md)). Needs `SLIMM_PUBLIC_ADDRESS`. An application of your own goes first, for each service by itself. | yes |
| `SLIMM_PUBLIC_ADDRESS` | unset | This server's own https address as members open it, without a path. Only the sign-in portal needs it. | yes |
| `SLIMM_DISCORD_API` | `on` | Whether bots written for Discord can connect: the addresses `/api`, `/gateway` and `/cdn`. `off` closes them all and the app hides what is for such bots; pictures those bots linked under `/cdn` stop showing. Copying a Discord server and linking accounts do not depend on it. Any other word stops startup. | yes |
| `SLIMM_SLACK_CLIENT_ID` | unset | The Slack app members link their accounts through, which makes copied messages theirs ([slack-import.md](slack-import.md#linking-slack)). Set all three or none; with none, there is no Slack link unless a sign-in portal offers it. | yes |
| `SLIMM_SLACK_CLIENT_SECRET` | unset | That app's client secret. | yes |
| `SLIMM_SLACK_REDIRECT_URI` | unset | This server's `/links/slack/callback` under its public https address, exactly as registered at Slack. | yes |
| `SLIMM_SPACE_LIST` | `off` | Whether members can keep a locked list of their other Spaces here ([decision 0174](decisions/0174-your-spaces-follow-you.md)). Meant for the official Space only: the app asks no other one, so `on` does nothing on your own server. Any other word stops startup. | yes |
| `SLIMM_SLACK_IMPORT` | `on` | Whether the owner of the Space can copy a Slack workspace from its export file ([slack-import.md](slack-import.md)). `off` closes the two addresses it uses and the app does not offer it; what was copied stays, and can be removed. Any other word stops startup. | yes |
| `SLIMM_SLACK_IMPORT_MAX_BYTES` | `8589934592` (8 GiB) | The largest export file taken. It lies under the media directory while it is read, next to an index of its messages, so the server asks for free room of seven times the file. | yes |
| `SLIMM_STEAM_API_KEY` | unset | Your Steam Web API key, from steamcommunity.com/dev/apikey. Set it with the redirect URI or neither; with neither, members cannot link Steam or show what they play (decision 0115). | yes |
| `SLIMM_STEAM_REDIRECT_URI` | unset | This server's public Steam callback, for example `https://chat.example.com/links/steam/callback`. | yes |
| `SLIMM_LIVEKIT_URL` | unset | The address clients can reach LiveKit on, for example `wss://livekit.example.com`. | voice overlay only |
| `SLIMM_LIVEKIT_API_KEY` | unset | The key LiveKit knows this deployment by. | voice overlay only |
| `SLIMM_LIVEKIT_API_SECRET` | unset | The matching secret, at least 32 characters (a shorter one still works but logs a warning, and a later release will refuse it). Set all three LiveKit variables or none; with none, every voice route answers 501. | voice overlay only |
| `SLIMM_LIVEKIT_SERVICE_URL` | derived from `SLIMM_LIVEKIT_URL` | Where this server reaches LiveKit for roster and kick calls, for example `http://livekit-api:7880` on the compose `internal` network. Set it when `SLIMM_LIVEKIT_URL` goes out through a proxy such as Cloudflare, which adds roughly 100 ms to every call. | voice overlay only |
| `SLIMM_ENCRYPTED_CALLS` | `off` | Not ready for a Space people use, leave it off: only the Linux and Android apps can take part, and everybody else is kept out of an encrypted call. `direct` makes calls between two people and group calls end-to-end encrypted, `all` voice channels as well ([call-encryption.md](call-encryption.md)). | voice overlay only |
| `SLIMM_CALL_PEOPLE_MAX` | unset | The most people in one call, whatever a channel allows. Unset, only the channel decides. | no |
| `SLIMM_PUSH_RELAY_URL` | unset; `deploy/.env.example` sets `https://relay.slim-m.space` | Base URL of the push relay that wakes phones ([Phone notifications](../deploy/README.md#phone-notifications)). Unset or blank, push is off and nothing is sent to any relay. `http://` is refused unless it is loopback or private-range. | yes |
| `SLIMM_PUSH_RELAY_KEY` | unset | Bearer key sent to the relay. Unset, the server gets its own from the relay once and keeps it sealed under the data key (decision [0168](decisions/0168-a-server-gets-its-own-push-key.md)). A key set here always wins and is never replaced. | yes |
| `SLIMM_ADDONS_REPO` | `Slim-m-org/slim-addons` | The `owner/repo` the Dock reads as the official module source, always from `raw.githubusercontent.com`. The older `NC1107/slim-addons` is tried too. | yes |
| `SLIMM_CODE_RUNNER_URL` | unset | Base URL of a Piston instance you run. Unset means no Run button on code blocks. | yes |
| `SLIMM_MEMORY_LIMIT_BYTES` | the cgroup limit | Overrides the memory ceiling the server refuses new WebSocket connections near. With no limit found, connections are always admitted. | yes |
| `SLIMM_BACKUP_STATUS_DIR` | unset | Where the backup container writes `status.json`, read-only here. Unset, Server health shows backups as not set up. | yes, `/backup-status` |
| `SLIMM_ALERT_MIN_DISK_FREE_MB` | `2048` | Free MiB on the data disk under which admins are alerted. With the default they are also alerted when under 10% and under 20 GB are free; any other number is the whole rule. `0` turns the alert off. | yes |
| `SLIMM_PRE_UPDATE_COPY` | `on` | Copy the database before an update changes it ([Updating](#updating)). `required` stops the start when no copy can be made, instead of updating without one. `off` makes none, for a machine whose operator already copies the database before every update. Any other word stops startup. | yes |
| `SLIMM_PRE_UPDATE_KEEP_DAYS` | `14` | Days before such a copy is deleted. At least 1. | yes |
| `SLIMM_CRASH_DUMPS` | unset, no dumps | Set to `on` to let a crash leave a dump and a debugger of the server's own user attach. See [Crash dumps](#crash-dumps). | yes |
| `SLIMM_CONTROL_SOCKET` | unset | Path of a Unix socket on which a program on this machine may ask the server to end while nobody needs it, and learns when to start it again. For servers started on demand; unset, the server never ends by itself. See [Sleeping between visits](internals.md#sleeping-between-visits). | no |
| `SLIMM_CONTROL_FD` | unset | In place of `SLIMM_CONTROL_SOCKET`: the number of a listening Unix socket handed down by whoever starts the server. Set only one of the two. | no |
| `SLIMM_MOVE_GATE_URL`, `SLIMM_MOVE_GATE_KEY` | unset | For whoever hosts servers for others: the gate through which this one copies a Discord server with the host's own bot, and the key it is known by there. See [A copy with the bot of the host](discord-compat/hosted-move.md). | key |
| `SLIMM_DISCORD_LINK_URL` | unset | With `SLIMM_MOVE_GATE_KEY`: the page of the host where members say who they are at Discord, in place of an application of this server's own. | no |
| `SLIMM_HOST_LINE_URL`, `SLIMM_HOST_RESET_URL` | unset | For whoever hosts servers for others: where this one asks its host for what the owner wants of it, and the host's page for an owner who lost their password. See [The line](discord-compat/hosted-move.md#the-line). | no |
| `SLIMM_LISTEN_FD` | unset | Number of a listening socket handed down by whoever starts the server, used in place of `SLIMM_BIND_ADDRESS` and `SLIMM_PORT`. A TCP or a Unix socket; 0 is allowed. Behind a Unix socket the address of a visitor is read from `X-Forwarded-For`. | no |
| `SLIMM_SPACE_RUN` | unset | How often this server has been started, counted by whoever starts it on demand. App connections kept over a sleep are taken up again only by the very next start. | no |
| `SLIMM_MIGRATE` | unset | `only` brings the database up to this version and ends, with exit code 0 when that worked. No server is started. `never` starts the server, but not on a database that is older than it. For updates that want to do this in a step of its own. | no |
| `SLIMM_CHECK` | unset | `1` looks whether this version can run on the database and ends, with exit code 0 when it can: the database is whole and has exactly this schema, somebody can sign in, and a message can be written. Nothing of it is kept, nothing is sent, and the files stay as they are. It prints one line of JSON with `schema` and the number of `messages`. No other server may have the database open. | no |
| `SLIMM_BUILD_ID` | unset | Identifier `/version` reports, 1 to 12 letters or digits. Read when the server is compiled, so it does nothing on a running one. | not applicable |

A few things follow from the "no" entries.
The compose file passes the push relay pair and the other tunables, blank or at the server's own default.
The port, database path, attachments directory and modules directory stay with the image.

## Server logs

The server writes every log line twice: to stdout, which `docker compose logs server` shows, and to rotating files in `/data/logs` (decision 0129).
`docker logs` is lost each time the container is recreated, which every update and Watchtower redeploy does; the files are on the data volume, so they outlive a redeploy, a restart and a host reboot.

- Files are named `slimm-server.YYYY-MM-DD.NNN.log`, a new one each UTC day and whenever one reaches an eighth of `SLIMM_LOG_MAX_BYTES` (at most 32 MiB).
  A restart appends to today's newest file.
- They are kept for `SLIMM_LOG_KEEP_DAYS` days and at most `SLIMM_LOG_MAX_BYTES` in total, oldest deleted first.
- The backup container does not copy them.
- Read them on the host under the `slimm_data` volume (`docker volume inspect slim-m_slimm_data` gives the path); the server image has no shell, so `docker compose exec server ls` does not work.
  An admin can also download the newest 16 MiB from Space settings, Server health, Logs.

How much is logged is a Space setting, under Space settings, Server health, Logs, and changes at once without a restart:

| Mode | Adds to `SLIMM_LOG` |
| --- | --- |
| Off | nothing: warnings, errors and lifecycle events at the default `info` |
| Compact | one debug line per event from calls and voice, sync and the socket, sign-in, push and media, and one per HTTP request |
| Verbose | every slim-m debug and trace line, with source locations, at most 50 lines a second from any one place |

Turn on Compact before reproducing a bug, and Verbose when Compact does not show enough; Verbose fills the size budget fastest, so the files then reach back less far.
No mode writes passwords, tokens or message text.

## Debug reports from members

"Send debug log" in Settings puts a member's app log under Space settings, Server health, Logs, for 30 days (10 per person).
For each call the log also holds the microphone and speaker type (built in, USB, Bluetooth, hands-free), sample rate, channels, maker and model words from their names (no other words, so no person's name) and the sound settings in use.
The text starts with the date, time zone, app version, system, window size, call state and whether the last run ended on screen (a crash out of focus is not told apart from a quit), and the log holds `step` lines naming screens and actions (decision 0170).
Manage server reads and deletes them.
The "Read debug logs" permission reads them and nothing else, so a bot that sorts reports needs no other right: give it a role with that permission alone.
`GET /debug-logs` pages newest first with `before`, so a program that wants only new ones stops at the first one it has seen.

## Crash dumps

The server's memory holds messages, tokens and keys, and Linux can hand a crashed process's memory to a collector on the host, such as `systemd-coredump`, also from inside a container.
So the server marks itself not dumpable and sets its core limit at start, and the compose files and the connector supervisor set the same limit for every container they make.
A crash is still in the [server logs](#server-logs), and the collector may note that it happened, without the memory.

To debug a crash or attach a profiler, set `SLIMM_CRASH_DUMPS=on` and, under compose, `SLIMM_CORE_LIMIT=-1` in `.env`, recreate the containers, and clear both afterwards.
A dump written while it is on holds everything above, so delete it once you are done.

## When the disk is full

Below 16 MiB of free room (or 32 files) the server saves nothing new and answers `nothing can be saved right now, try again shortly`.
Everything that is there can still be read, people can still sign in, and it saves again by itself at twice that room.
Deleting is allowed as long as the disk takes the note of it.
On btrfs the server keeps the small index beside the database (`slimm.db-shm`) out of copy-on-write, because that file has to be writable when nothing else is.
An older Linux may not honour this when another program takes the very last room; the server then ends, with nothing lost, and its restart policy starts it again.

## Admin alerts

Holders of Manage server are told, in the app and by push, when LiveKit is unreachable for 2 minutes, the data disk is low (under 10% and under 20 GB free, or under 2 GB, unless `SLIMM_ALERT_MIN_DISK_FREE_MB` says otherwise), a background sweep misses 3 runs, the backup failed or is over 48 hours old, an update ran without a copy of the database, blob sealing waits for room on the backup disk, a profile picture cannot be proven whole for the backup, a module is turned off by its circuit breaker, the push relay stops answering or this server has no key the relay accepts, or someone outside your local network reaches the server over plain http.
Each kind pushes at most once per 6 hours and sends a recovery notice.
Each admin can turn them off for themselves under Settings, Notifications, Server alerts; the list in Space settings, Server health still shows them.
Decision 0108 has the detail.

## What is encrypted, and what is not

This is what protects your members' data today, stated plainly.

- In transit: TLS between a client and your reverse proxy (Caddy, or Cloudflare and your proxy).
  Behind that, the proxy talks plain http to the server over the compose network, and the server talks plain to LiveKit and the listener over the internal compose network.
  Call media is encrypted hop by hop with DTLS-SRTP, and the LiveKit server decrypts it; calls are not end-to-end encrypted.
- Push notifications: each payload is sealed to one device's own key before it leaves the server, so the relay, Apple and Google carry ciphertext and a coarse kind.
- At rest, sealed: two-factor secrets, the push relay key and the secrets you give modules and connectors are encrypted under the data key (see below), and a hashed credential (passwords, tokens, bot and webhook secrets) is stored only as a hash.
- At rest, sealed when you turn it on: with `SLIMM_BLOB_SEALING`, attachments, kept originals, previews, profile pictures and export archives are sealed under the data key; see [Sealing attachments at rest](#sealing-attachments-at-rest).
- At rest, encrypted when you turn it on: with `SLIMM_DATABASE_SEALING`, the database, its write-ahead log, SQLite's temporary files and the module databases, which together hold every message, direct message, canvas, transcript, search index and setting; see [Encrypting the database](#encrypting-the-database).
- At rest, not encrypted: everything else.
  With both settings off that is every message and file, on the data volume, in backups and in a Litestream replica unless you encrypt those.
  With both on it is:
  - The server logs.
  - The names, sizes and times of the files on the volume, module ids among them, and how big the database is.
  - The facts file beside each backup snapshot.
  - The export file of a Slack workspace and the index made of it, under `/data/media/imports`, while it is being copied; both are deleted when the copy ends, or after 7 days without anything happening.
  - The one video that the optional video transcoder works on, which it holds in its own memory and never on a disk ([Compressing stored videos](../deploy/README.md#compressing-stored-videos-optional-off-by-default)).
  - `asleep.json` and `asleep-sockets.json`, which a server that sleeps leaves: what `/version` answers anybody, when it wakes next, and the ids of the members and devices that were connected.
  Sealing attachments alone does not seal what derives from them in the database: the extracted text of uploaded files that search keeps, and the space theme backdrop pictures.
  Use full-disk or volume encryption on the host if that matters to you.
- Not end-to-end: the server reads all content by design, so search, history, moderation and bots work.
  Operators and anyone with access to the host can read it.

## Routes a proxy must never block

Never block `/version` or `/identity/proof` at the proxy: apps ask both before they send a sign-in, and hold it back while something else answers there.

## Reverse proxy timeouts for uploads

An attachment upload is one request whose body can take minutes on a slow uplink, and the server allows it 30 minutes.
A proxy that cuts the request body sooner answers 502 and the upload fails, so the read timeout in front of the server must be at least 30 minutes.
Traefik is the one that bites: its entrypoint read timeout defaults to 60 seconds.

```yaml
# Traefik static configuration
entryPoints:
  websecure:
    transport:
      respondingTimeouts:
        readTimeout: 30m
```

```caddyfile
# Caddy: no read timeout is set by default; if you set one, keep it at 30m or more
{
	servers {
		timeouts {
			read_body 30m
		}
	}
}
```

```nginx
# nginx, in the location that proxies to the server
client_max_body_size 0;
client_body_timeout 30m;
proxy_read_timeout 30m;
proxy_send_timeout 30m;
proxy_request_buffering off;
```

A CDN in front, Cloudflare included, has its own limits that you cannot raise.
The client sends a file as one plain request only when its share of the measured link carries it in about 5 seconds, and everything larger as a resumable upload session.
A session's first part is the whole file when its share carries it in 20 seconds, and otherwise parts are sized to the measured speed, at most 16 MiB, so a dropped or cut request resumes where it stopped.
A part that stops moving for 20 seconds is resumed by the client itself, since a proxy such as Traefik holds back the server's early answer to a stalled body until its own read timeout.
Keep the proxy timeout raised all the same: it is what lets a slow request finish the first time.

## Ports and voice off the LAN

Text chat needs only 80 and 443 reaching Caddy.
Voice and screen share need more, and Docker publishing a port does not open it on your router or cloud firewall.
For a call to carry media from outside your network, forward all of these to the host:

- 7881/tcp, the fallback for a client that cannot send UDP.
- 50000-50003/udp, the call media.
- 3478/udp, STUN and TURN.

Each follows its `LIVEKIT_*` variable in `.env`, so change the variable if something else holds the port.
An older `.env` with `LIVEKIT_UDP_PORT_START` keeps working and uses that one port; [deploy/README.md](../deploy/README.md#voice-and-screen-share) says more.
TURN over TLS is not configured.
LiveKit only ever advertises it on 443, which Caddy holds, so enabling it needs a router on 443 that splits TURN out by name; [deploy/README.md](../deploy/README.md#turntls-needs-443-and-a-router-that-splits-it-by-name) says how.
Until then a client on a network that allows only outbound 443 cannot use TURN to get out.
The live slim-m deployment differs from this in a few places; see [prod-voice-topology.md](prod-voice-topology.md).
The symptom of a missing forward is a call that joins and then carries no media; see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#voice-joins-then-there-is-no-sound-or-video).

## Sealing attachments at rest

`SLIMM_BLOB_SEALING=true` seals every file the server keeps under its media directory: attachments, the originals kept beside compressed photos, previews, profile pictures, banners, call tile pictures, linked-account pictures, data export archives and resumable uploads in progress.
Each file is `slim-m blob v1`: a header with a random salt, then 64 KiB chunks, each ChaCha20-Poly1305 under a key derived from the data key and that salt.
A download or a range request opens only the chunks it touches, and a truncated or reordered file fails to open instead of reading back short.
An attachment's file is named by an HMAC of its sha256, so a listing of the directory does not say which known files are stored.
A fixed-name file keeps its name and gains `.sealed`.

**Before you turn it on.**
Sealing waits until the data key is recoverable: held outside the data volume (`SLIMM_DATA_KEY` or `SLIMM_DATA_KEY_FILE`), or exported and confirmed (see [The data key](#the-data-key)).
Until then files stay plain, `GET /space/data-key` reports `blob_sealing: waiting_for_recoverable_key`, and the data key alert says so.
Confirming the export turns sealing on at once.
Put the variable in the compose file or its override, as with the key, because Watchtower keeps only what the running container has.

**What happens to the files you already have.**
A sweep seals them, attachments and kept originals newest first, then profile pictures, at most `SLIMM_BLOB_SWEEP_BYTES_PER_SEC`.
It stands aside while any upload is in progress.
Each file is sealed beside its plain copy and recorded before the plain copy is removed, so a download running at the same time never fails.
Plain previews are dropped and derived again, sealed, the next time they are asked for.
The nightly backup mirrors the sealed files under their new names while it keeps the plain ones its retained snapshots still name, so the backup target needs room for a second copy of the media until those snapshots expire.
The sweep reads the backup's last status and pauses while the target has less free space than the media still stored plain, which it would copy again.
While it waits, a Backup alert says how much room is missing and Space settings, Server health shows the pause; a status older than 48 hours no longer holds it back, since the stale backup is alerted on its own.

**Backups need no key.**
The server records each sealed attachment's stored name, ciphertext size and ciphertext sha256 in the `sealed_blobs` table.
`scripts/backup.py`, the restore drill and `scripts/restore.py` read that table: they copy sealed files as they are and check them against what the server recorded, so no backup or restore container ever holds the data key.
A restored server needs the key to open them, so keep it with the database backup as [The data key](#the-data-key) describes.
Backups taken before sealing keep the plaintext files until their retention lapses; delete old snapshots and run `--prune-mirror` if you want them gone sooner.

**A plain copy that is not its content.**
Before the sweep seals a plain attachment or kept original, it checks the file is the size the database records and, for an attachment, that its bytes hash to its name.
A copy that fails is never sealed or served as that content.
Its bytes are kept for you, sealed under the data key like any other file, as the attachment's keyed name followed by `.damaged` (`.orig.damaged` for a kept original), and the plain copy is removed, so no plaintext stays under the media directory.
The server logs an error naming the attachment and the file (`file=`), and the attachment reads as missing until you restore it from a backup taken before the damage.
No row names a set-aside copy, so the backup does not copy it, and the orphan sweep never removes it.

To inspect one, write its bytes out with the key the server loads:

```bash
docker compose exec -T server slimm-server open-damaged /data/media/attachments/<file> > damaged.bin
```

`-T` keeps the bytes intact.
Add `--key-file <path>`, a path inside the container such as a Docker secret, when an earlier data key sealed it.
The command checks every chunk first, so a wrong key or a damaged file prints nothing.
To remove one, delete it under the `slimm_data` volume on the host (`docker volume inspect slim-m_slimm_data` gives the path); the server image has no shell to do it from inside.

**Rollback floor.**
The release that adds sealing also adds migration 229, the `sealed_blobs` table, which marks the blob format.
An older server image refuses to start on a database that has it ("migration 229 was previously applied but is missing"), so it can never write plain files beside sealed ones it cannot read.
Roll back by restoring a database and media from before the upgrade.
Turning `SLIMM_BLOB_SEALING` off again is safe: new files are written plain, and sealed files still open as long as the key is there.

## Encrypting the database

`SLIMM_DATABASE_SEALING=on` encrypts `slimm.db` and every module database under `/data/modules`.
Whoever gets the disk, a backup or a copy of the folder without the data key cannot read a message, a name or a setting in them.
It does not protect against someone who controls the running server: the server has the key in its memory while it runs.
A page of a file that was changed or moved by somebody else is refused, but an older copy of a page or a whole file put back in its place is not noticed.
Attachments and pictures are files of their own, which [`SLIMM_BLOB_SEALING=true`](#sealing-attachments-at-rest) seals.
**The two switches together are what most people mean by "encrypted", so set both.**

Losing the data key then loses everything, backups included, and nobody can get it back.
Keep a copy of the key away from this machine before you turn this on.

### Turning it on

1. Move the data key out of the data volume into a file only the server can read, and name it in `SLIMM_DATA_KEY_FILE`, as [The data key](#the-data-key) describes.
   The file has to belong to uid 65532 with mode 0600 or 0400.
   The server refuses to encrypt while the only key is the one beside the database, while others can read its file, and while it comes from `SLIMM_DATA_KEY`: `docker inspect` shows the environment.
   It reads the file at the start and never again.
2. Make a backup, and make sure there is as much free space on the data volume as the database takes, plus 32 MiB.
3. Stop everything that has the database open, a Litestream container included, set `SLIMM_DATABASE_SEALING=on` and start the server.

With the compose file from this repository that is five steps.
Add `docker-compose.override.yml` to `COMPOSE_FILE` when your `.env` sets that, or Compose does not read it.

1. Update to a version that can do this, see that it runs, and take a backup:

   ```bash
   docker compose run --rm --no-deps backup python3 /scripts/backup.py \
     --backup-root /backup --database-path /data/slimm.db \
     --media-dir /data/media --modules-dir /data/modules
   ```

2. Write the key into a file, copy that file to somewhere that is not this machine, and then give it to the server's user:

   ```bash
   docker compose exec -T server slimm-server export-data-key > slimm-data.key
   sudo chown 65532:65532 slimm-data.key && sudo chmod 400 slimm-data.key
   ```

3. Mount it, in `docker-compose.override.yml`:

   ```yaml
   services:
     server:
       environment:
         SLIMM_BLOB_SEALING: "true"
       volumes:
         - ./slimm-data.key:/run/secrets/slimm_data_key:ro,z
   ```

4. Set `SLIMM_DATA_KEY_FILE=/run/secrets/slimm_data_key` and `SLIMM_DATABASE_SEALING=on` in `.env`, run `docker compose up -d`, and look for `the database is encrypted now` in `docker compose logs server`.
5. Delete the key that still lies in the data volume, because whoever gets the volume would have it too:

   ```bash
   docker compose run --rm --no-deps --entrypoint rm restore /data/slimm-data.key
   ```

The server writes an encrypted copy beside the database, checks it, and puts it in the old one's place; this takes a few seconds for each gigabyte.
It can be killed at any moment: until the swap the old database is whole and in use, and the next start begins again.
With too little space it says so and changes nothing.
The blocks the plain file took are free afterwards, not wiped, and backups from before stay plain; delete those when you no longer need them, and use a new disk when the old one could be examined.
Copies a restore or you left on the data volume (`slimm.db.*`, and other files in `modules/` that are not named `<module id>.db`) stay plain as well.
Administrators see an alert that names them until they are deleted.
The [copies made before earlier updates](#the-copy-made-before-an-update) are deleted by the server itself, and the log says so.
So update first and encrypt in a later start: after it there is no copy to go back to until the next update.
A module database that is damaged is left as it is and only that module goes without its data; the alert and the log name it.

### What changes for you

- A start without the key, or with another one, stops with a message and changes nothing.
- `sqlite3` cannot open the files. `slimm-server export-database <file>` writes a plain copy that only its owner may read, also while the server runs; delete it when you are done.
- The [nightly backup](#backups-and-restore) works as before and needs `SLIMM_BACKUP_STATUS_DIR`, as the compose file sets it.
  The server must be running, because the backup has no key and asks it for the snapshot.
  The snapshot is encrypted; beside it lies a plain `.facts` file with media file names and digests, the ids those belong to, module ids and the schema version.
  While a snapshot is taken it needs room for a second copy of the database on the data volume.
- A restore needs the key, as it does for sealed secrets.
  `scripts/restore.py` puts the key file you give it beside a plain database, but never beside an encrypted one: there it only checks the key, and says so.
  When it signs everyone out, the server does that at its next start.
- Litestream cannot replicate an encrypted database, and its container refuses to start.
  The nightly backup is the alternative, copied to another machine: its snapshot is encrypted, but a day old at worst where a replica is seconds behind.
  The plan for this feature asked for 24 hours of Litestream replication of an encrypted database; that is not met and still open.

### Handing the key over without a file

A host that keeps keys on another machine can start the server with the key on an inherited descriptor, such as a pipe or a memfd, and name its number in `SLIMM_DATA_KEY_FD`.
The server reads it once and closes it, so the key is in no file and in no environment.

### Changing the key

Stop the server and run `slimm-server change-data-key --new-key-file <file>` with the old key still configured; the file holds base64 of 32 random bytes.
It needs the same free space as turning encryption on, and can be run again after a kill.
Then put the new key where the server reads it and start.
Backups from before still need the old key.
The copies made before earlier updates are deleted, because they do not fit the new key, and the command says how many.
When the old key does not open a stored value or a module's data, the change stops, names it and changes nothing.
`--leave-unreadable` at the end of the command goes on: what was named stays as it is, under whatever key it has, and is lost unless that key turns up.
With `SLIMM_BLOB_SEALING` it then seals every uploaded file again under the new key, one at a time, so it needs room for the largest of them, and about as long as copying them all takes.
If it is stopped on the way, run it again or start the server with the new key: either goes on where it stopped, and the server serves nobody before it is done.
Until then the database keeps the old key, sealed under the new one, so every file can be read at any moment.
Previews are made again when somebody asks for them, and an upload that was not finished has to be sent again.

### Going back

Set `SLIMM_DATABASE_SEALING=off`, stop the server and run `slimm-server unseal-database`.
With compose that is `docker compose down`, then `docker compose run --rm --no-deps server unseal-database`, then `docker compose up -d`; the key stays where it is.
Turning the setting off alone changes nothing: an encrypted database stays encrypted.

### Making everything unreadable for good

Destroy every copy of the data key and stop the server.
The database, the module databases, sealed attachments and every encrypted backup are then noise.
What was never encrypted stays readable: backups from before, attachments stored plain, and server logs.

## Two-factor authentication

Members can turn on TOTP (an authenticator app) from their own settings, under Two-factor authentication.
Enrolment is two steps: the server issues a secret, and only a confirmed code switches the factor on and returns ten one-time recovery codes.
The operator sets the deployment policy in Space settings, under Members, Signing in, Two-factor authentication.

| Policy | Effect |
| --- | --- |
| Nobody new can turn it on (`off`) | New enrolments are refused. A factor someone already enabled is still enforced. |
| Anyone who wants to (`optional`, the default) | Members choose. |
| Required of admins (`required_for_elevated`) | An administrator without a second factor is refused deployment-wide admin actions until they turn one on. Sign-in and enrolment still work. Bots, and moderators without the administrator permission, are not asked (decision 0048). |

Five wrong codes in a row lock the factor for 15 minutes.
A code works once, within 30 seconds either side of the current step.
The secret has to be stored so the server can recompute codes, so it is encrypted with a key that does not live in the database (see below).
A copy of the database file alone, a Litestream replica included, cannot generate codes for enrolled accounts.

### The data key

The data key protects what the server must read back and cannot hash: two-factor secrets, module secrets and, once the key is recoverable, the server's identity seed (the secret behind the fingerprint members pin).
With `SLIMM_BLOB_SEALING` on it also seals attachments and the other media files, so losing the key then loses every sealed attachment.
A copy of the database alone, a Litestream replica included, therefore cannot generate two-factor codes or sign as this server.

The key is read from `SLIMM_DATA_KEY` when that is set, then from the file `SLIMM_DATA_KEY_FILE` names, then from `slimm-data.key` next to the database file.
The last is created the first time the server starts, with mode 0600, and holds 32 random bytes as base64.
A variable that is set but unusable stops the start and never falls through to the next source.
An unreadable `SLIMM_DATA_KEY_FILE` names the path and uid 65532, the user the server image runs as, which must be able to read it.
The server logs which source it used when it starts.
Secrets stored in the clear by an earlier version are encrypted the next time the server starts, with no action on your side.
The server refuses to start when sealed secrets exist and none of the three sources has a key, because a fresh key would silently lock out every member with two-factor on.
Restore the key, or clear the factors (`slimm-server clear-totp <username>`) and start once with `SLIMM_DATA_KEY_ALLOW_NEW=1`.

**Keeping the key off the data volume.**
While the key lives only in the data volume, losing the volume loses it, so the server keeps an alert open for administrators until you do one of these:

1. Run `docker compose exec server slimm-server export-data-key > data-key.b64`.
   The key goes to the file and its checksum goes to your terminal.
   Store the file somewhere that is not this server, and type the checksum in the app under Space settings, Server health, below the data key alert (or send it to `POST /space/data-key/confirm`).
2. Or move the key out of the volume: save it to a file the host keeps (mode 0400, readable by uid 65532), mount it as a Docker secret, and set `SLIMM_DATA_KEY_FILE=/run/secrets/slimm_data_key` (or put the value in `SLIMM_DATA_KEY`).
   Put the variable in the compose file or its override, because Watchtower keeps only what the running container has.
   Then run `slimm-server check-data-key --db /data/slimm.db --key-file <that file> --media-dir /data/media` from the server image, and only afterwards delete `/data/slimm-data.key`.
   The check opens the database read-only and also reads what its `-wal` file still holds, so it answers as the server's start would, even on a read-only mount while the server runs.
   A copy that has a `-wal` file but no `-shm` file beside it can only be checked from a writable directory.
   A key an earlier start allowed with `SLIMM_DATA_KEY_ALLOW_NEW=1` passes, as it does at the server's start, and the check names what that key still cannot open.
   `--media-dir` lets it open the sealed profile pictures, which the start never checks; when they are the only sealed data, they are what tells a wrong key.

If a `slimm-data.key` stays in the volume beside a key from a variable, the variable's key is used when it opens the sealed rows, the file is ignored, and an alert names it as safe to delete.
The server refuses to start only when the variable's key cannot open the sealed rows and the file's key can; the message says to swap them.

**What sealing the identity changes.**
The server seals its identity seed as soon as the key is recoverable (outside the volume, or an export confirmed) and no older database copy could still hold the raw seed.
Until then the seed stays raw and a database-only restore keeps the server identity.
Once sealed:

- A database restored without the key cannot sign as this server and, for the same reason, derives none of the keys rooted in it (connector, module caller, link preview and download link keys).
  `scripts/restore.py` therefore refuses a sealed database without `--data-key-file`, and checks the key against the restored database with `slimm-server check-data-key` run from the server image.
  The check also opens the sealed profile pictures the backup holds, and prints what the key cannot open.
  The compose `restore` container has no docker, so it cannot run that check and refuses a sealed restore until you pass `--skip-key-check`, which you do only after running `check-data-key` yourself or from a host with docker.
  `--skip-key-check` also restores past a check that refused the key or could not run, with a warning.
- Every `slimm.db*` file in the data directory other than the live database, its WAL and its shared memory (`.before-restore-*` copies, `.bak-*` copies), and every copy in `pre-update/`, may hold the raw seed from before it was sealed.
  Sealing waits and raises an alert naming them until you delete them, or set `SLIMM_KEEP_DB_COPIES=1` to keep them knowingly.
  Backup snapshots, Litestream generations and volume snapshots taken before sealing keep the raw seed until you expire them.
  The same goes for what a restore moves aside: it warns.
- The release that adds this is a rollback floor.
  An older server image refuses to start on the database ("migration 228 was previously applied but is missing"), which is deliberate: it would otherwise derive keys that differ from the ones in use.
  Roll back by restoring a database from before the upgrade.
- If the key is lost, the identity and everything derived from it are lost with it.
  Start once with `SLIMM_DATA_KEY_ALLOW_NEW=1` and the server mints a new identity and keeps an alert open for a week with its new fingerprint.
  Members must re-pin with the fresh fingerprint (or a fingerprinted invite), and connector and module credentials stop working until they are reissued.

**Rolling back to a version without the data key.**
After the first start on a version with the data key every two-factor secret is sealed, so an older server image cannot read them and two-factor sign-in fails for those members.
To go back, either clear the factor for each affected member with `slimm-server clear-totp <username>` and let them enrol again, or restore a database backup taken before the upgrade (which holds the secrets in the clear).

**Back the key up, and back it up apart from the database.**
Litestream and `scripts/backup.py` carry the database, not this file, which is the point of keeping them separate.
A database restored without its key cannot open the stored secrets, so those members cannot complete a two-factor sign-in with an authenticator code.
Their sign-in answers 409 with `code` `totp_unreadable` and says so; a recovery code still works, because those are stored as hashes.
The server logs an error at start-up when that is the case, and keeps a data key alert open that names those members, and another naming any module secrets it cannot open, until each is dealt with.
Recovery is the same as for a lost authenticator: an administrator or `slimm-server clear-totp <username>` clears the factor and the member enrols again.
A module secret it cannot open reads as unset until an administrator enters it again.
With the compose deployment the file lives in the `slimm_data` volume at `/data/slimm-data.key`.
`slimm-server export-data-key` prints the key the server would load without ever creating one; `docker compose cp server:/data/slimm-data.key ./slimm-data.key` also works while it is in the volume.
Generate a key of your own with `openssl rand -base64 32`.

## Signing in

A wrong password counts against the account as well as against the caller's address, so a guesser who rotates addresses is still slowed.
After 10 wrong passwords in a row each further one doubles a delay that starts at 15 seconds and never passes 15 minutes.
While the delay runs, sign-in for that account answers 401 like any wrong password, even with the right one, and takes as long as one that was checked, so it does not reveal whether the account exists.
A second count per account, across every address, allows 30 wrong passwords before the account itself is slowed, with the same doubling delay capped at 5 minutes.
A correct password clears both counts, and so does 15 minutes without a wrong one.
If `SLIMM_TRUST_PROXY_HOPS` looks wrong for the traffic, the server logs one warning the first time it sees it.
The same goes for a request that carries `X-Forwarded-For` from a peer outside `SLIMM_TRUSTED_PROXIES`: the header is ignored, and the warning names the peer address to add.
The delay is capped on purpose: somebody who knows a username can slow its owner down but cannot lock them out for good.

### When someone loses their authenticator

A member who has lost the device but still has a recovery code signs in with that code.
A member who has lost both needs an administrator to clear the factor: open the member's card, then the moderation menu, then Account, then Clear two-factor.
That calls `DELETE /admin/users/{id}/totp`, which needs the ADMINISTRATOR permission.
It removes the factor and its recovery codes, signs the member out everywhere, and writes a `totp_cleared` row to the moderation audit log naming the administrator.
The member then signs in with their password alone and can enrol again.

An admin-issued password reset code does not clear the factor.
It sets a new password and revokes sessions, and the next sign-in still asks for a code.
So a member who forgot both their password and lost their authenticator needs two admin actions: a reset code and a clear.

### When the only administrator loses both

Read this before you turn the factor on for the account that owns the deployment.
The administrator's clear needs a signed-in session with ADMINISTRATOR, and the sign-in itself asks for a code, so a sole administrator who has lost both the authenticator and the recovery codes cannot use it.
For that case the server binary has a command that works on the database directly:

    slimm-server clear-totp <username>

Run it where the server runs, with the same `SLIMM_DATABASE_PATH` the server uses.
With the compose file that is:

    docker compose exec server /usr/local/bin/slimm-server clear-totp <username>

(`docker compose run --rm server clear-totp <username>` works too, since the image's entrypoint is the binary.)
It removes the factor and its recovery codes, signs the member out everywhere, and writes a `totp_cleared` row to the moderation audit log with no actor, because nobody was signed in.
It prints how many sessions it signed out, and exits non-zero if no account has that name or the account has no factor.
The username is matched without regard to letter case.
It is safe to run beside the server, but a device that is already connected can stay connected until it next reconnects.
The member then signs in with their password alone and can enrol again.

## Links made through a sign-in portal

With `SLIMM_LINK_PORTAL` set, a portal says who a member is at Discord or Slack.
If you hear that a portal's key was stolen, list the links made since that day:

    docker compose exec server /usr/local/bin/slimm-server portal-links 2026-12-31

[portal.md](portal.md) says what the columns mean and what to do then.

What else is true here:

- If another member holds ADMINISTRATOR, they can clear yours from your card without the command.
- Turning the factor on, and deleting an account, both ask for the account password, so a stolen session token cannot do either (decision 0048).

Keep the recovery codes somewhere other than the phone, and give a second person ADMINISTRATOR before you enrol on the owner account.
[deploy/README.md](../deploy/README.md) covers backups, and a restore from before you enrolled also removes the factor, along with everything else since.

## Mail

A Space can ask new members to prove a mail address (space settings, off by default).
That needs a mail server of yours: set `SLIMM_SMTP_HOST` and `SLIMM_SMTP_FROM`, and a login if it asks for one.
The settings page shows when the mail server takes no mails (a single refused recipient does not count), and the log says why, without the address.

What is kept:

- The address itself is never stored and never logged. It is in memory until the mail is handed over. Your mail server may log it on its own.
- A keyed hash of the address stays with the account until the account is deleted, or until 30 days after a ban when the account was banned and is deleted. Switching the check off deletes every such hash at once. With it one address makes one account, and a banned person cannot use theirs again. Nobody can read the address back from it, but whoever has both the database and the data key can check a guess. Both lie in the data folder until you keep the key elsewhere (see "The data key").
- The hash of the code, and how often somebody asked and from which network (also a keyed hash), are kept for a day at most.
- When the data key is lost these hashes are worth nothing, and the server deletes them.

A mail holds the code and the name of the Space, and nothing a stranger could have written.
An account gets at most six codes a day, an address six mails a day, one network 20 codes an hour, and the server sends 100 mails an hour.
Behind a public proxy that is not in `SLIMM_TRUSTED_PROXIES` everybody seems to come from one address, so this limit and the check for returning people do not work until you add it.
Somebody who gets no mail can still be let in by hand.

## Usernames

Usernames are unique without regard to letter case, so `Alice` cannot register beside `alice`, and sign-in ignores case.
Migration 0095 added the index.
A deployment that already held a colliding pair kept the name for the account that was active most recently: one with a live session first, then by latest session use, else latest device activity, else latest message, with ties going to the earliest account.
Every other account in the group was renamed to its own name plus `_` and the last eight hex digits of its id.
`username_collision_renames` records the old and new name of each, so you can tell those members what to sign in with.
Display names were not touched.

## New account limits

For a while a new account cannot send links, pictures or files, add webhooks, mention everyone, or start a private conversation or group with somebody it shares no conversation with.
Plain text, reactions, calls, answering whoever wrote first and writing to moderators all work.
The point is to make coming back with a fresh account after a ban dull, and to stop spam.

A Space sets it under Invites, in Joining: automatic, off, 1 hour, 1 day, 3 days or 7 days.
Automatic is 1 day where anybody may join without an invite, and off where an invite is needed.
It is what a Space has until somebody picks something else.
People who are already there are never limited: not the accounts that existed when the server was updated, and not the members a Space has when the limit is turned on or made longer, whether by this setting or by opening the Space.
For somebody who had to wait to be let in, the time starts when the last step ended.

Not limited: anybody with a moderating permission, bots and webhooks, anybody a person gave a role by hand, and anybody a moderator freed from the member's menu (Moderate, Lift limits, needs Kick members).
A role that came with an invite, an import or a bot does not count.

The server refuses with status 400 and `code: new_account`, so an older app shows the sentence as it is.
A link means `http://` or `https://` outside code.
While limited, one message may also name at most 8 different people or roles.
The options of a bot's slash command are not checked, since only the bot reads them.
What is given to a module, as a command, inside its app, in a shared room or on a canvas tile, is held like a message, since the module may post it again.
What is typed into a bot's form is not checked.

## Push previews

Whether a notification shows the message text is one choice per account, not per device.
An account that never chose gets `DEFAULT_PUSH_PREVIEW` (`src/notifications.rs`), which is on.
To flip the default for everyone who has not chosen, change that constant and nothing else; the account value is resolved when a push is sealed.
Decision [0054](decisions/0054-push-preview-default-on.md) has the old-client caveat.
A channel mentioned in the text shows its name only to those who may view that channel, and reads `#channel` for everybody else.

## Modules and module sources

Modules are WebAssembly programs the server runs in-process, installed from Space settings, Modules and bots.
All Dock routes need MANAGE_SERVER.
[modules/building-modules.md](modules/building-modules.md) is the author's guide, and this section is about what you approve.

The official source is the repository in `SLIMM_ADDONS_REPO`.
You can add up to 8 community sources, each a GitHub `owner/repo`, with `POST /space/dock/sources`; list them with `GET /space/dock/sources` and remove one with `DELETE /space/dock/sources/{sourceId}` (decision 0046).
Everything is fetched from `raw.githubusercontent.com`, and only the repository slug is configurable, so a source cannot point at an arbitrary host or at your LAN.

Community sources get the same checks as the official one and no stricter ones: each module's manifest pins its artifact's SHA-256 and the server refuses a mismatch.
Nobody reviews a community module for you, so installing one is trusting its author with whatever you approve for it.
The Dock labels a community module with its `owner/repo`.

- A module id has one owner. The official source always wins, and an id installed from one source cannot be installed from another until it is uninstalled; both refuse with 409.
- Removing a source does not uninstall anything. Modules from it stay installed and enabled but stop receiving updates until the source is added again. The official source cannot be removed.
- Enabling a module is refused with 409 if another enabled module already owns one of its slash keywords.

Approving a module means two separate things.
Its own permissions are granted to roles by you, and nobody holds them implicitly, administrators included.
Its host capabilities are approved per install, in switches that start off.
The Private network switch lets `net.fetch` reach your whole home network, minus this server, the container's own networks, docker bridge networks, your docker host once its LAN address is listed in `SLIMM_DOCKER_HOST_ADDRESS` or `SLIMM_DIRECT_ADDRESSES`, and anything in `SLIMM_MODULE_LAN_DENY`.
It does not lift Tailscale's ranges or the networks of virtual machine and container programs; `SLIMM_OUTBOUND_ALLOW` names exceptions.
When the server is on the host's network and has public IPv6, every public address in its IPv6 network counts as your home network too, its own included: link previews do not fetch from them and a module needs this switch.
A website on the same computer or in the same IPv6 network therefore gets no preview until `SLIMM_LINK_PREVIEW_ALLOW` names its address.
A module with the switch also reaches the server's own public IPv6 address, and with it whatever listens there; `SLIMM_MODULE_LAN_DENY` closes it.
The server's log names the refused address and the setting, at most every ten minutes.
The server cannot learn the docker host's LAN address from inside its container, so set `SLIMM_DOCKER_HOST_ADDRESS` before approving Private network.
The list is in [modules/building-modules.md](modules/building-modules.md#host-capabilities); `kv.store` is private key-value storage, small and capped, and `message.post` posts as the person who ran the module, in the channel they ran it from.
A new build of a module's wasm needs every capability approved again except `kv.store` and `room.state`.
A module with no approval can compute from its input and nothing else.
Each run is also bounded by memory, wall-clock and fuel limits.
The defaults are 16 MB, 1 second and 50 million fuel, a manifest may raise them, and the host caps them at 256 MB, 10 seconds and 2 billion fuel.

## Webhooks

A webhook lets a tool post into one channel.
Create one in Space settings, under Modules and bots, Webhooks; it needs MANAGE_SERVER.
The URL (`/webhooks/{webhookId}/{token}`) is the credential and is shown once, because the server keeps only a hash of the token.
New URL in its menu replaces the URL and the old one stops working at once; Revoke ends the webhook.
Create, rotate and revoke all appear in the moderation audit log.
A webhook can post text and bounded embeds, and cannot read, edit, delete, upload or mention everyone.
[webhooks/pointing-tools-at-slim-m.md](webhooks/pointing-tools-at-slim-m.md) has the payload rules and per-tool notes, and decision 0030 has the model.

## Bots

A bot is an account with a token, made in Space settings under Modules and bots, Bots; it needs MANAGE_SERVER.
The token (`slimbot_...`) is shown once, together with the same token in the shape a bot written for Discord expects.
A new bot holds what `@everyone` holds and nothing more, and you grant the rest through roles like any member, including administrator.
So treat a bot token like an admin password if the bot holds a powerful role.
If one leaks, revoke the bot: its WebSocket closes and its next request returns 401 immediately.
Removing a bot from the Space also revokes its session, and restoring it brings the same token back unless you revoked the token yourself first.
A bot cannot create another bot.
If you upgraded across 0.128.0, check the channel and category permissions of each bot that had a role of its own with no permissions.
That upgrade removed those roles together with their per-channel rows, so a channel that kept such a bot out may now let it in.
Setting a bot's permissions to none today keeps every deny its role carried, as a deny on the bot itself.
For one of our own bots the app writes the compose file, and [bots/adding-a-bot.md](bots/adding-a-bot.md) says how to run it.
[bots/building-bots.md](bots/building-bots.md) covers what a bot can do, and the choice between webhook, bot and module is decision 0035.

## Backups and restore

What somebody was told is saved is on the disk by then, so a power cut takes no confirmed message, as long as the disk really writes when it is asked to; each change waits for that once, so a disk that needs 100 ms for it, as some SD cards do, stores about nine changes a second.

Three things need backing up: the SQLite database, the media directory and the module data files.
The data volume of a connector, only for one that declares a volume, is a fourth, and `scripts/backup.py` does not copy it.
Its name is `slimm-v-<instance>-<run id>`, where the last part is a generated run id and not the connector's id, so look the exact name up first with `docker volume ls --filter label=org.slim-m.managed-by=slimm-supervisor --filter label=org.slim-m.role=volume`.
Stop its connector, then copy it with `docker run --rm --mount type=volume,src=<name>,dst=/from,readonly -v "$PWD":/to alpine tar -C /from -czf /to/connector.tar.gz .`.
Check the archive with `tar -tzf connector.tar.gz`, because a wrong name makes Docker create an empty volume and the copy still succeeds.
Litestream, if you enable it, streams only the database.
`scripts/backup.py` takes a consistent snapshot of the database, mirrors every file it references (attachments, avatars, the space banner and icon, profile banners, call tile pictures, linked-account pictures and kept originals), and copies each module data file with `VACUUM INTO`, with `--keep N` to prune old database snapshots.
`scripts/restore-drill.py` restores the newest snapshot to a scratch path, runs `PRAGMA integrity_check`, checks every referenced file is in the mirror, by the sha256 the snapshot recorded wherever it recorded one, and runs `PRAGMA integrity_check` on every module data file in the mirror.
A file the server rewrote under the same name since an older snapshot (a replaced avatar, an attachment deleted and uploaded again) keeps its older copy in the mirror's `versions/`, so every retained snapshot still drills and restores.
A file the server changes while a backup runs is looked up in a second snapshot, which replaces the first when the change was real, so the snapshot kept still drills; a file that keeps changing through three snapshots is named in the run's warnings and the next run takes it.
A live file that is damaged or gone while the mirror holds its good copy is reported, the run exits 3, and the mirror keeps the copy.
It exits non-zero on any problem.
`scripts/restore.py` puts a backup back: with the server stopped, `docker compose run --rm restore` fills an empty data volume from the newest snapshot, and `--force` replaces an existing database after moving it aside.
`--list` shows each snapshot with the migration it is at, `--before-migration N` picks the newest one without migration N, and `--allow-missing-files` restores a backup that lacks some of the files its database references.
The older server names only the lowest migration it does not know, so after going back over more than one update it may then name another number: run the restore again with that one added, as `--before-migration N --before-migration M`.
Every run removes the versions no retained snapshot references, so a file the server keeps rewriting holds one older copy per retained snapshot that recorded different bytes, not one per rewrite.
The mirror files themselves only grow unless you pass `--prune-mirror` (`SLIMM_BACKUP_PRUNE_MIRROR=1` for the nightly container), which removes the ones no retained snapshot references once the newest snapshot verifies.
With it, the `--keep` window is the delay before a deleted attachment or account avatar leaves the backup disk; without `--keep` every snapshot is retained, so nothing is ever forgotten.
The nightly container takes the same flag, copies each file through a `.partial` and rename so a cut-off run keeps the last good copy, and runs once at startup when `status.json` is missing or older than about 24 hours.
`restore.py` compares attachments in an existing data directory by sha256 and replaces a damaged one from the mirror.
With `--force` it also revokes every session and refresh token in the restored database (`--no-revoke-sessions` skips that), so members sign in again and a login revoked since the snapshot stays revoked; bot sessions end too and a bot cannot sign back in, so the restore lists the bots that need a new token in their environment.
A restore returns the database to the snapshot, so re-run any account deletions and password changes made since it was taken.
Run as a non-root user it warns with the `chown -R 65532:65532` command the server user needs.
Neither script backs up `.env`, which holds your LiveKit and Litestream secrets, or the data key (`slimm-data.key`, `SLIMM_DATA_KEY` or `SLIMM_DATA_KEY_FILE`), which opens the stored two-factor secrets and the sealed server identity (see [The data key](#the-data-key)).
The commands, the container invocation and the sensitivity of a snapshot are in [deploy/README.md](../deploy/README.md#backups-optional).
With an age recipient file (`SLIMM_BACKUP_AGE_RECIPIENTS`) the database snapshot and the module data files are written encrypted, and the nightly drill, which holds no identity, checks structure and each file's SHA-256 against the one recorded when it was written.
Once in a while run the manual drill with the offline identity (`restore-drill.py --age-identity`), which checks authentication tags and restores the data for real; `restore.py --age-identity` does the same for a restore.
Media mirrors hold each file as the server stores it: sealed under the data key once [blob sealing](#sealing-attachments-at-rest) is on, plain before that; old plain snapshots stay until you delete them; [Encrypted backups](../deploy/README.md#encrypted-backups-age-optional) has the setup, the drill and the Litestream move (a new `-age` replica path, a sidecar that refuses to mix plain and encrypted, and a replica identity that has to live on the host).
Take a backup immediately before upgrading, because migrations only go forward.

**After "Compress stored media".**
Images and videos that were compressed, in Settings, Storage or by a copy with "Compressed", are stored as `<id>.small`, and the originals are gone from the server.
The backup mirrors the smaller files and keeps the originals for as long as a snapshot from before still names them, so the backup target needs room for both until then.
Until then those snapshots are also the only way to get an original back.
The scripts have to be from the same version as the server or newer: an older `backup.py` does not find such a file under its plain name and reports it as missing.
Update the checkout that the backup container runs before you start.
A restored database needs the files of the same backup: `restore.py` brings both.
Where only the database goes back, the server looks at the files when one is asked for and uses the smaller one where the original is gone.
It cannot bring an original back.

## The web client image

`ghcr.io/slim-m-org/slim-m-web` is nginx plus a release web build.
The compose stack runs it and Caddy serves it at `/app/`; `SLIMM_WEB_CLIENT=0` in `.env` switches it off.
With your own proxy, route `/app` and `/app/` to it.
It follows `SLIMM_VERSION` like the server.
If it fails to load channels, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#the-web-client-says-could-not-load-channels).
[deploy/README.md](../deploy/README.md#web-client-image-slim-m-web) has the Caddy block and the rollback.

## Updating

Take a backup, `git pull`, set `SLIMM_VERSION` in `.env` to the release you want (compose refuses to start without it), and run `docker compose up -d --remove-orphans`.
The compose files and the image go together, so a pinned old version also needs that release's tag checked out.
A deployment from before 0.66.0 needs the `COMPOSE_FILE` line in `.env` to keep voice.
A deployment that relied on the old `latest` default must now set it once; `latest` still works but follows whatever `main-builds` last published, which can be an unreleased server build.
Caddy, LiveKit and Litestream are pinned in `docker-compose.yml` and you bump those there.
Rolling the image back is not enough on its own, because migrations are forward-only; you restore a database from before the upgrade and put `SLIMM_VERSION` back to match.
[deploy/README.md](../deploy/README.md#upgrading) has the steps.

### The copy made before an update

When a new version has database steps to run on a database that already exists, the server first copies the database into `pre-update/` beside it (`/data/pre-update/` in the compose deployment).
The newest two stay, and each is deleted after `SLIMM_PRE_UPDATE_KEEP_DAYS` days.
The log says where it lies and the command that goes back with it.
To go back to the version before:

```bash
docker compose down
docker compose run --rm restore --force --before-migration N
# set SLIMM_VERSION in .env back, check out that release's tag, then
docker compose up -d
```

`N` is the number in the older server's `migration N was previously applied but is missing`.
If your checkout is older than the server's version (Watchtower updates only the image), its restore script does not know these copies and answers that no snapshot is from before migration N.
Then name the copy, as the server's log line does: `docker compose run --rm restore --force --db-snapshot /data/pre-update/slimm-step....db`.
Going back needs no backup and leaves messages' files where they are; only the database is replaced, the one in place is kept beside it, and everyone signs in again.
It checks every page of the copy first, which took 12 minutes at 10 GB on a fast disk, and needs room for the database once more.
Whatever was written after the update is gone, as are account deletions and password changes made since.

The copy of an [encrypted database](#encrypting-the-database) is encrypted under the same key.
The same commands go back to it, and the server needs its data key at the next start as always.
The restore script cannot open such a copy: it takes the number from the file's name and checks only that the file has the shape of an encrypted database, and the server refuses a damaged page when it reads it.
With `--data-key-file`, on a host with docker, the server's own check tries the key first.
Keep the database that was moved aside until you have seen the server run.
A version from before `SLIMM_DATABASE_SEALING` existed cannot open an encrypted copy.

A server whose commits also go to a second place makes no copy and says so in the log, because that place would bring the newer state back over it; with `SLIMM_PRE_UPDATE_COPY=required` it does not update.
The restore script puts no older database into the folder of a server with a second place, neither such a copy nor a backup, and says what to do instead.
A backup can still be restored into an empty folder, for a server without a second place.
With `off` nothing is copied and no folder is made; copies from before are still deleted when their days are over.
A server that sleeps between visits deletes them when it wakes.

It is not a backup: it lies on the same disk and holds no media files.

- **Room.** The copy is made only when the disk beside the database has room for twice the database (the copy, and what the update itself writes) plus 256 MiB.
  Without it the log warns, admins get an alert, and the update goes on with no way back; `SLIMM_PRE_UPDATE_COPY=required` stops the start instead, with the database untouched.
- **Time.** The server answers nothing until the copy and the update are done.
  On btrfs, XFS and others that can share blocks the copy moves no data (0.8 seconds for 1.2 GB).
  Elsewhere it is the disk's own speed: 1.2 GB took 3 seconds and 10 GB took 9 on a very fast SSD with the compose file's limits (2 CPUs, 512 MB), and a slower disk takes in proportion.
  After 5 minutes, or as soon as it is clear that it would take longer, the copy is given up, with the same warning and alert as without room; `SLIMM_PRE_UPDATE_COPY=required` waits as long as it takes.
  The log tells how far it is every 10 seconds or so.
  The image's health check gives a starting server 10 minutes before it counts as unhealthy, so `docker compose up -d` waits rather than gives up.
  A server that crashes at its start still fails `up -d` at once; one that hangs is reported after about 11 minutes.
  If something of your own restarts a container that does not answer (autoheal, a Kubernetes liveness probe), give it the same time: a restart in the middle throws the copy away and begins it again.
- **Private data.** A copy holds everything the database held, including messages and accounts erased since, until it is deleted.
  Lower `SLIMM_PRE_UPDATE_KEEP_DAYS` or delete the folder by hand when that matters.
  A copy made before the server identity was sealed holds the raw seed, so sealing waits for it to go ([The data key](#the-data-key)).
  A server older than the one that made a copy does not delete it, so delete it yourself if you stay on the older version.
An update may need free space on the data disk of up to twice the size of the database; with less it stops, says so, and goes on at the next start once there is room.
If you want to hold clients to a minimum version after an upgrade, set `SLIMM_MIN_CLIENT_VERSION`, and only when an old client genuinely cannot work against the new server.

A call-audio listener with `WHISPER_LANGUAGE=en` moves to another speech model with its next image and downloads 663 MB once; [deploy/README.md](../deploy/README.md#the-speech-model) has what changes and how to go back.

### Before the version that can copy a discord server

For its release notes, and to know before updating:

- Take a backup first, by hand, and keep it somewhere the nightly pruning does not reach.
  An older server cannot read the changed database, so going back means restoring that backup, and what was written after it is lost.
  [Backups and restore](#backups-and-restore) has the commands.
- The first start takes some seconds longer.
  It was 2 to 4 s at a million messages, where it had been about 0.3 s, measured on test data.
- Kick Members now also removes people from the server until they sign in again, where it only covered timeouts, nicknames and taking somebody out of a call before.
  Roles that already hold it get this with the update, so look at who holds it.
  The app calls this permission "Remove members" and has no button for this kind of removal yet: bots and the API use it.
  Its "Remove from Space" still takes Ban members.
- The picture of a custom emoji can be loaded by its number without signing in, as on discord.
- A module in wasm's text format is no longer accepted, only compiled modules.
- A bot that opens many new private conversations is slowed down: twenty at once, then one every five seconds.
- Bots written for discord can connect from this version on.
  `SLIMM_DISCORD_API=off` closes that part (`/api`, `/gateway` and `/cdn`), including the emoji pictures above.
  The log says so at the start.
  Copying a discord server still works with it off.
  It does not switch off the bots themselves: their accounts and their slim-m tokens go on working on slim-m's own API.
  So it is no answer to a leaked token; revoke that one or give the bot a new one.
- When somebody is removed together with what they wrote, the first 1,000 messages are gone with the answer and the rest goes shortly after it.
  Letting them back in ends that, and so does a restart; the log says at the stop how many messages were left.
- After copying a server from discord, reset the token of the bot you copied it with in discord's developer portal.
  Until then, whoever got hold of that token can use the bot on discord.
- Discord voice bots need one more service, the voice bridge (`ghcr.io/slim-m-org/slim-m-voice-bridge`).
  It is off by default, and [deploy/README.md](../deploy/README.md#discord-voice-bots-optional-off-by-default) has the steps to turn it on.
- Moving a community here is in [discord-compat/guide.md](discord-compat/guide.md).
