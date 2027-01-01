# Self-hosting slim-m

A minimal production stack for a friend group.
It wires up the slim-m server, Caddy for automatic TLS, and an optional Litestream sidecar that streams the SQLite database to S3-compatible storage.
Voice and screen share are a second compose file you add when you want them.

The stack also serves the [web client](#web-client-image-slim-m-web) at `/app/`, so friends can join from a browser.
To only try slim-m on your own computer, use `docker compose -f deploy/try.yml up -d` and open `http://localhost:8080`.

Once it is running, [docs/OPERATING.md](../docs/OPERATING.md) lists every setting and covers two-factor, modules, webhooks and bots, and [docs/TROUBLESHOOTING.md](../docs/TROUBLESHOOTING.md) is organised by symptom.
[docs/self-host-walkthrough.md](../docs/self-host-walkthrough.md) is a timed run through all of it on a clean machine, from installing Docker to an upgrade across more than 150 migrations.

**Text chat on its own is a complete deployment, not a degraded one.**
The server treats a missing SFU as a normal configuration and answers 501 for every voice request, so a group who only want to type need no LiveKit keys and no second DNS record.
Start there; adding voice later is one line in `.env` and does not disturb anything already running.

## Prerequisites

- A host (a VPS, or a box at home with a public IP) with Docker and the Docker Compose plugin installed.
- One DNS record pointed at that host, for the slim-m API domain. Voice needs a second one; see below.
- Ports 80 and 443 (TCP and UDP) reachable from the internet. Voice also needs the call ports in `.env`.

### Which distributions

Any 64-bit Linux works that runs Docker Engine 26 or newer with Compose 2.26 or newer; only the installation of Docker differs.
On 2026-12-26 the whole guide (install, first account, calls, restart, backup, restore, update, move) was followed in virtual machines with Ubuntu 24.04 and 26.04, Debian 12 and 13, Fedora Server 45, AlmaLinux 9 and 10, openSUSE Leap 16.1 and Arch Linux.
`scripts/distro-check.sh` repeats the core of that on one cloud image.

- **Take Docker from its own package source** (`https://download.docker.com`) where it offers one: Ubuntu, Debian, Fedora, AlmaLinux, Rocky Linux, RHEL and CentOS Stream.
  The packages are `docker-ce` and `docker-compose-plugin`, and <https://slim-m.space/host/> has the commands.
  Docker advises against its `get.docker.com` script for lasting use.
- **openSUSE Leap and Arch** have no such source: use their packages `docker` and `docker-compose`.
  Ubuntu's own `docker.io` and `docker-compose-v2` work as well, so a server that has them can stay as it is.
- **Podman does not replace Docker here.** `podman-docker` provides a `docker` command without `docker compose`.
- **Docker starts at boot by itself on Ubuntu and Debian only.** Elsewhere run `sudo systemctl enable --now docker`.
- **firewalld and ufw need no extra rule to reach the ports this stack publishes.** Docker opens those itself, and `firewall-cmd --reload` or `ufw reload` leaves them open. That also means neither of them closes a published port.
  The exception is TURN with ufw on a server that has the public address itself, as rented ones do: LiveKit's relay reaches its own media port through the host, and ufw drops that.
  `sudo ufw allow 50000:50003/udp`, or your own `LIVEKIT_UDP_PORTS`, opens it. Tested on 2026-12-26; it was the same with the older files.
- **SELinux** stays on. The mounts of host files in the compose files carry the `z` option, so Docker labels `deploy/`, `scripts/` and the backup folder for containers; on a computer without SELinux it does nothing.
  That label goes on everything below the folder, so `SLIMM_BACKUP_DIR` and `SLIMM_AGE_DIR` must each be a folder of their own, never a home folder or the top of a disk with other things on it.
  A mount you add yourself needs it too. `docker-compose.connectors.yml` mounts the Docker socket and was not tried with SELinux enforced for containers.

### If you are behind CGNAT, or have no public IP

The list above assumes inbound connections reach your host, which is what Caddy needs for a Let's Encrypt certificate and what voice needs for media.
Plenty of residential connections cannot do that: a CGNAT address is shared, so there is no port to forward, and a dynamic address breaks a DNS record every time it changes.
This is not an edge case for the audience this project is for, so it is worth deciding before you start rather than discovering at the first failed call.

Three ways through it, in the order most people should try them:

- **Dynamic DNS**, if you have a real public IP that simply changes. Your router or a client updates the A record; everything else in this document works unchanged.
- **A tunnel** (Cloudflare Tunnel, Tailscale Funnel, or similar), if you have no forwardable port at all. The tunnel terminates TLS and reaches your host outbound, so Caddy's certificate step becomes the tunnel's job rather than yours.
  Tell Caddy to trust the tunnel, or every caller shares one sign-in rate limit: [Behind a CDN or a tunnel](#behind-a-cdn-or-a-tunnel).
- **LAN only**, deliberately. Everything works between devices on your own network and nothing reaches it from outside, which is a real answer for a household.

**The catch worth knowing before you pick a tunnel.** An HTTP tunnel carries signalling and text, and it does not carry WebRTC media, which is UDP.
So a tunnel can give you a working text deployment and calls that connect and then carry no audio, which looks like a broken app rather than a networking choice.
Voice over a tunnel needs TURN reachable separately (see [Voice and screen share](#voice-and-screen-share) below), or it needs the media ports genuinely forwarded.

The same trap applies to a forwarded deployment that forwards only 80 and 443: signalling works from anywhere, media does not, and calls fail only for people outside your network.
If calls work at home and not away, the media ports are the first thing to check, not the caller's device.

### Running on a LAN only

Phones need a little care here, so it is worth reading before you pick plain http.

- **https is still the smoothest path, and on a LAN it takes one extra step.**
  The bundled Caddy gets its Let's Encrypt certificate over ports 80 and 443, so it needs those reachable from the internet at least for the challenge.
  For a name ending in `.internal`, `.local`, `.home.arpa` or `.localhost`, or a bare IP address, Caddy does not ask Let's Encrypt at all: it signs the certificate with its own local authority, which no device trusts yet.
  Copy that authority's root out with `docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt .` and install it on each device, or use plain http as below.
  A DNS-01 certificate for a real domain with no open port needs a Caddy image built with your DNS provider's module, which the pinned image is not.
- **Plain http to a private address** (`http://192.168.x.x:8080`, `http://box.local`) is accepted by the apps. Public addresses always need https, and the app refuses plain http for them.
- **iOS** allows it through App Transport Security's local-networking exception, which covers `.local` names, unqualified hosts and private IP literals only.
- **Android** cannot express IP ranges in its network security config, so the config permits cleartext only for `localhost` and `.local` names. The app's own http and WebSocket traffic does not go through that policy, so a private IP address works in practice, but anything handled by the OS media stack would still refuse cleartext to an IP. Use a `.local` name or https if something like that misbehaves.
- **Voice and screen share** need LiveKit to hand out the host's LAN address. By default it discovers and advertises your public address, which devices on the LAN reach only if your router loops traffic back, so a call joins and carries no sound. Set both of these in `.env`, then `docker compose up -d`:

  ```
  LIVEKIT_USE_EXTERNAL_IP=false
  LIVEKIT_NODE_IP=192.168.1.20
  ```

  `LIVEKIT_DOMAIN` must also resolve on the LAN to this host and carry a certificate the devices trust, as above.
- **The web client** cannot use the microphone or screen capture from a plain `http://` page, because browsers require a secure context. Desktop and phone apps are not affected.
- **The web client** cannot reach a plain `http://` server on another address than the page it was loaded from, because the web image's content security policy and the browser's mixed-content rules block it. Sign-in says so; serve the Space over https, or open it at its own address.
- **What degrades offline:** push notifications (they go through the push relay to FCM and APNs), link previews and GIF search. Text, DMs, attachments, voice and the canvas do not depend on the internet.

## One-command walkthrough

```bash
git clone https://github.com/Slim-m-org/slim-m.git
cd slim-m
cp deploy/.env.example .env
# edit .env: SLIMM_VERSION, SLIMM_API_DOMAIN and ACME_EMAIL. That is all that is required.
docker compose up -d
```

On a machine with the images already pulled this is healthy in about ten seconds; the first pull adds a minute or so.
If `docker` asks for `sudo`, add yourself to the `docker` group and sign in again.

Caddy sends `Strict-Transport-Security` with a one-year `max-age` and no `includeSubDomains`, so a browser that has seen the domain once refuses plain `http://` for it.
Do not serve the same name over plain http afterwards, and add `includeSubDomains` yourself only if every subdomain is https too.

## Claim it, before you tell anyone the address

**The first account to register becomes the administrator.**
Do this now, before the domain is in anyone else's hands.

Until somebody registers, the deployment has no roles, no channels and no administrator, so the invite requirement cannot apply - there is nobody to have issued an invite.
Registration is open to whoever reaches it, and by the time `docker compose ps` looks healthy Caddy is already serving the API publicly.
Whoever gets there first is the permanent owner of the space.

That window is usually seconds and usually harmless, and it is how the deployment is meant to be claimed.
It is only dangerous if you stand the stack up, share the address, and register later.
The server says so in its own startup log while it is unclaimed:

```
this deployment has no administrator yet; the first account to register
claims it, so register yours before sharing the address
```

Once you register, that warning stops and joining follows the space's join policy, which defaults to invite-only.

## Getting yourself in

Open `https://<SLIMM_API_DOMAIN>` in a browser and choose "Open in web", or install a client from [docs/INSTALL.md](../docs/INSTALL.md) - on the same machine the quickest is usually the Linux tarball or, on Fedora, `dnf copr enable nc1107/slim-m && dnf install slim-m-client`.

On first run it asks which space to join. Give it your `SLIMM_API_DOMAIN`, as an https address:

```
https://chat.example.com
```

The app pins your server's key silently the first time it connects. If the key ever changes, it stops with a warning and shows five words. Your server logs the same five words at startup:

```bash
docker compose logs server | grep "server identity"
```

If a client ever warns, compare its words against that line before trusting it.

Then create your account. That first registration claims the deployment and makes you its administrator.

## Letting a friend in

The join policy defaults to invite-only, so your friends need a code rather than just the address.

In the app, open a channel and press **Invite a friend** at the top of the member list.
A window shows the link, who it lets in and for how long, and you copy it from there.
**Space settings → Joining and invites → Invites** makes longer-lived ones.
Send them the invite link, which carries both the server address and the code, so they do not have to type either.

They install a client the same way, open the link, and land on the join screen with both fields filled in.
If their app ever warns that the server changed, they will be asked to check five words with you, so keep your server's five words somewhere you can read them out.

If you would rather let anyone with the address sign up, there is **Who can join** in **Space settings → Joining and invites**. Only do that if you are comfortable with strangers registering.

## Phone notifications

A new server sends phone notifications from the start, through the relay of the slim-m project at `https://relay.slim-m.space`.
There is nothing to set up: the server asks the relay for a key of its own a moment after its first start.
Apple and Google only take notifications for the store apps from whoever holds the keys of those apps, and that is the relay.

**What the relay sees:** your server's IP address, which device to wake, when, and what kind of notification it is (a message, a mention, a call).
It never sees the message, who wrote it, or the name of your Space: the content is sealed to the device, and your server does not say who it is when it asks for the key.
It keeps each device token next to your server's key, with the time it was last used, until about 90 days without use.

**To turn it off,** delete the value after `SLIMM_PUSH_RELAY_URL=` in `.env` and run `docker compose up -d`.
Phones then show new messages only while the app is open.

**To turn it on for a server you already have,** put this line in `.env` and run `docker compose up -d`:

```
SLIMM_PUSH_RELAY_URL=https://relay.slim-m.space
```

An update never does that for you.

**If the relay cannot be reached,** the server keeps trying with growing pauses and everything else works.
After a few tries holders of Manage server see an alert.

**Your own relay:** [slim-m-relay](https://github.com/Slim-m-org/slim-m-relay) is open, but it only works with apps you build and sign yourself.
The apps from the stores can be woken only with the Apple and Google keys of the slim-m project, which cannot be given out.

## Adding voice and screen share

Voice lives in `docker-compose.voice.yml`, an overlay rather than a replacement.
Turn it on with one line in `.env`:

```
COMPOSE_FILE=docker-compose.yml:docker-compose.voice.yml
```

Before that line does anything useful you also need to uncomment `LIVEKIT_DOMAIN` in `.env`, point a second A/AAAA record at this host for it, and generate a key pair:

```bash
docker run --rm livekit/livekit-server:v1.14.1 generate-keys
```

Then `docker compose up -d` as usual, and `docker compose ps` shows `livekit` alongside the rest.
You can also pass the files by hand instead of setting `COMPOSE_FILE`:

```bash
docker compose -f docker-compose.yml -f docker-compose.voice.yml up -d
```

Once the overlay is in play the three LiveKit settings are required and Compose refuses to start until they are set, naming the missing one.
That is deliberate: half-configured voice that comes up and then fails at call time is worse than not starting.

`SLIMM_VERSION` in `.env` is required and has no default: set it to a published server release, which is the number after the newest `server-v` on the [releases page](https://github.com/Slim-m-org/slim-m/releases) that is not marked Pre-release (that one is still being built).
The client and schema releases on that page count on their own, and their numbers have no server image.
A default of the rolling `latest` tag would let a plain `docker compose pull` run an unreleased build, or step across a migration without notice.
Bump it on every upgrade rather than leaving it: a stale tag is a server that predates every security fix since.
`SLIMM_VERSION` is read from `.env`, so pinning never means editing `docker-compose.yml`.
`SLIMM_API_DOMAIN` and `ACME_EMAIL` are required the same way, and `docker compose` names the one that is missing instead of leaving Caddy to fail on an empty value.

`LIVEKIT_API_KEY` and `LIVEKIT_API_SECRET` have no defaults, on purpose.
They authorize minting a room token, so a placeholder default would be a publicly known credential on a publicly reachable SFU.

Check it:

```bash
curl https://<SLIMM_API_DOMAIN>/healthz   # -> ok
docker compose ps                         # server, web and caddy healthy, plus livekit if you enabled voice
```

`curl https://<SLIMM_API_DOMAIN>/version` reports what this deployment can do.
It also carries a `build_id`, the short git SHA the image was built from, which tells two deploys of one version apart.
A build made without one (a local `cargo run`, or `docker build` with no `SLIMM_BUILD_ID` build arg) leaves the field out.
Without the voice overlay it simply has no SFU, which is the expected answer rather than a fault.

## Call audio (optional, off by default)

A module with the `call.audio` power can turn a voice call into text.
It never gets the audio.
A separate service, the listener, joins the call as a hidden participant that can only listen, turns the speech of people who agreed into text on this machine, and hands the text to the server (decision 0105).
Nothing is sent to a cloud engine, and no audio is written to disk.

The listener is for a server that already has voice.
To turn it on:

1. Generate a secret: `openssl rand -hex 32`. Put it in `.env` as `SLIMM_LISTENER_SECRET`.
2. Set `SLIMM_LISTENER_URL=ws://listener-api:9400` in `.env`.
3. Set `COMPOSE_PROFILES=listener` and run `docker compose up -d`.
4. In Settings, Modules, install a module that asks for call audio, then pick the voice channels it may hear.

### The speech model

There are two engines, and `LISTENER_ENGINE` picks one (decision 0159).

- `parakeet`, for English only: one core per phrase, and it computes only the sound there is.
- `whisper`, for every other language and as the way back: it computes 30 s of sound for every phrase, however short.

`auto`, the default, takes Parakeet when `WHISPER_LANGUAGE` is `en` and whisper otherwise.
An English server should set `WHISPER_LANGUAGE=en`; it gets fewer word errors at a small part of the processor time (docs/research/listener-benchmark-2026-12-24.md).

The first start downloads the model once from Hugging Face into the `listener_models` volume and checks it against pinned sha256 sums: about 663 MB for Parakeet, about 148 MB for whisper's `ggml-base.bin`.
That download is the only traffic the listener makes of its own, and it carries no audio.
To avoid it, put the files at `/models/parakeet-unified-en-0.6b/` or `/models/ggml-base.bin` in that volume first.
If Parakeet cannot be fetched, the listener says so in its log and starts with whisper, and tries again at its next start.
A Parakeet file that does not match its checksum is fetched again.

**Updating a listener from before 2026-12-25.**
With `WHISPER_LANGUAGE=en` it moves to Parakeet by itself, downloads the 663 MB at its first start and no longer uses `WHISPER_MODEL`, `WHISPER_MODEL_URL` or `WHISPER_THREADS`.
Every other language, and no language, stays on whisper with the same settings as before.
`LISTENER_ENGINE=whisper` goes back, and the old model is still in the volume.
The listener needs its `default` network for that, or it stays on whisper.

Parakeet is licensed by NVIDIA Corporation under the NVIDIA Open Model License, and by running it you accept that agreement.
The agreement and the notice are beside the model and in the image at `/usr/share/licenses/slimm-listener/`.

`WHISPER_LANGUAGE` sets a language (`en`, `de`, ...); the default detects each phrase, which only whisper can.
The image is published for amd64 only.

### Text to speech

The same listener speaks the `/tts` command (decision 0142).
Someone in a call types `/tts hello` and a short-lived participant named "Their name (TTS)" says it into the call, with a synthetic voice made on this machine by Piper; the text also goes to the call chat.
There is nothing else to turn on: with the listener running, `/tts` works, and without it the command answers that text to speech is not set up.

The image carries Piper and downloads its voice, `en_US-lessac-medium` (about 63 MB), once into the `listener_models` volume, checked against a pinned sha256.
Set `PIPER_MODEL` to an empty value to leave text to speech off, or to another voice's `.onnx` in `/models` (its `.onnx.json` beside it) to use that one.
A line is at most 300 characters, a call holds five lines at a time, and a person gets two lines at once, then one every five seconds.
Each line is a short burst of CPU, a few core-seconds, and the listener makes at most two at once; plan for about 200 MB on top of the speech model.

### CPU and memory

Transcription runs on the CPU, on `LISTENER_THREADS` workers (default 4), one phrase at a time each.
It uses no CPU while nobody speaks.

- With Parakeet, each phrase uses one core. A lively call of five took 0.13 to 0.43 cores on average and under two at its peak on a Ryzen 5 7600. Plan for two cores and 2 GB of memory; `LISTENER_THREADS: 2` is enough.

- With whisper, each phrase uses `WHISPER_THREADS` cores (default 1). Plan for four cores and 1.5 GB of memory with the base model.

`LISTENER_RELEASE_MINUTES` (default 10) is how long after the last call or voice message the model stays in memory; 0 keeps it.
If the listener cannot keep up, it drops the oldest speech it has not transcribed, and ends the session after two minutes of that.
`LISTENER_MAX_SESSIONS` (default 2) is how many calls it hears at once; a request past that is told the listener is busy.

### Pointing it at LiveKit

The listener dials LiveKit itself, with a token the server mints.
If the public LiveKit address goes through a proxy, send the listener to the LAN address instead:

```
SLIMM_LISTENER_LIVEKIT_URL=ws://livekit-api:7880
```

When this is unset the listener uses the address clients use.

## Discord voice bots (optional, off by default)

A bot written for Discord can join a call, play sound and hear the people in it, without a change to its code.
A separate service, the voice bridge, carries that sound between the bot and LiveKit ([docs/discord-compat/voice.md](../docs/discord-compat/voice.md)).

It is for a server that already has voice.
To turn it on:

1. Generate a secret: `openssl rand -hex 32`. Put it in `.env` as `SLIMM_VOICE_BRIDGE_SECRET`.
2. Set `SLIMM_VOICE_BRIDGE_URL=ws://voice-bridge-api:9500` and `SLIMM_VOICE_BRIDGE_LIVEKIT_URL=ws://livekit-api:7880` in `.env`.
3. Add `voice-bridge` to `COMPOSE_PROFILES` and run `docker compose up -d`.
4. Open one more port:

| From `.env` | Default | Carries |
| --- | --- | --- |
| `VOICE_BRIDGE_UDP_PORT` | 50101/udp | The sound of every Discord bot, in both directions. |

Everything else goes through the Space's own address on 443, which has to be `https` with a certificate the bot trusts, because Discord's libraries accept nothing else.

A bot is told to send its sound to the address that `SLIMM_API_DOMAIN` resolves to.
Set `VOICE_BRIDGE_PUBLIC_ADDRESS` to this host's own name or IPv4 address when that is wrong: behind a CDN or a tunnel, or when the bot runs on the same network and the router does not loop traffic back.
A bot that joins and then stays silent has almost always run into a closed port or a wrong address, and the bridge says so in its log: `a bot's sound did not arrive`.

A bot needs the same rights as a person: View Channel, Connect, and Speak to be heard.

## Compressing stored videos (optional, off by default)

"Compress stored media" in Space settings, Storage, compresses stored images on its own.
With one more service, the video transcoder, it does the same for videos ([decision 0180](../docs/decisions/0180-original-or-optimized-files.md)).
Nothing starts by itself: an administrator presses "Analyze", sees how much would go and how long it takes, and then decides.
The originals are gone afterwards.
Videos that come with a Discord server copied as "Compressed" follow by themselves after the copy.

To turn it on:

1. Generate a secret: `openssl rand -hex 32`. Put it in `.env` as `SLIMM_VIDEO_TRANSCODER_SECRET`.
2. Set `SLIMM_VIDEO_TRANSCODER_URL=http://video-transcoder-api:9600` in `.env`.
3. Add `video-transcoder` to `COMPOSE_PROFILES` and run `docker compose up -d`.

Which videos stay as they are: those already compressed well, HDR, 10 bit and transparent ones, other unusual ones, and every one that would not get at least a quarter smaller.
The rest become H.264 in an mp4, which every browser plays, with the sound untouched and the same size, length and turn.

### What it needs

It uses two CPUs at a low share, so everything else on the machine comes first, and up to 3 GB of memory while it works.
The one video it works on lies in that memory and never on a disk.

| From `.env` | Default | Is |
| --- | --- | --- |
| `VIDEO_TRANSCODER_CPUS` | 2.0 | CPUs it may use at most. |
| `VIDEO_TRANSCODER_MEMORY` | 3g | Memory it may use at most, videos included. |
| `VIDEO_TRANSCODER_WORK_SIZE` | 1536m | Room for one video and its result. |

With the defaults a video of up to 850 MB fits, or 700 MB at 4K.
A larger one stays as it is until there is more room and somebody analyzes again; for 1 GB set 4g and 2g.

### Intel graphics

On a machine with Intel graphics the transcoder can use those, which is several times faster and leaves the processor alone.
Add the overlay and the number of the group that may use them:

```
COMPOSE_FILE=docker-compose.yml:docker-compose.video-graphics.yml
VIDEO_TRANSCODER_GRAPHICS_GROUP=<what stat -c %g /dev/dri/renderD128 prints>
```

Its log says at the start whether it works with the graphics or the processor.
This is for amd64 only.

### What it may do

The transcoder decodes files that strangers sent, so it is kept apart.
It has no network but the internal one, no volume, no key of the server and no word about whose video it has.
Each video gets a process of its own that can open no connection and no file but its own, with limits on time, memory and size, and ends with it.
When a video breaks it, nothing is lost and that video is left alone.

The image contains ffmpeg and x264 under the GNU General Public License, version 2 or later, as separate programs.
Their complete source is in the image at `/usr/share/source`, and the notice at `/usr/share/licenses/slimm-video-transcoder`.
H.264 is covered by patents in some countries; whoever sells a service with it should ask a lawyer.

## Backups (optional)

Litestream is off by default because it needs a real S3-compatible bucket.
To turn it on: fill in the `LITESTREAM_*` values in `.env`, uncomment `COMPOSE_PROFILES=litestream`, then re-run `docker compose up -d`.

The sidecar refuses to start while the bucket or either key is empty, so a half-filled `.env` shows as a restarting container with the missing name in `docker compose logs litestream`.
Once it runs, it reports its own health: `docker compose ps` shows `unhealthy` when the bucket cannot be listed (wrong bucket, endpoint or key) or the replica is more than five minutes behind the database.
The check runs every ten minutes, because each run lists the replica in the bucket, and it needs a first generation to exist, so a large database can show `starting` for a while after the first start.
A database encrypted with `SLIMM_DATABASE_SEALING` cannot be replicated: the sidecar says so and stops, and the nightly backup below is the way to keep a copy ([Encrypting the database](../docs/OPERATING.md#encrypting-the-database)).
Nothing sends an alert on its own: point whatever already watches your containers at the health status.

**Litestream replicates only the SQLite database file. Attachment and avatar bytes are not covered, neither are the module data files in `SLIMM_MODULES_DIR` (default `/data/modules`), and neither is the data key (`slimm-data.key`), which opens the stored two-factor secrets and the sealed server identity (docs/OPERATING.md, The data key).**
Back that key up apart from the replica: a restore without it leaves two-factor members unable to sign in until an administrator clears their factor.
They live on disk beside the database, at `SLIMM_ATTACHMENTS_DIR` (default `/data/media` inside the container, so the same `slimm_data` volume as the database), specifically because multi-megabyte blobs in the SQLite file would bloat what Litestream streams for no benefit.
That means restoring from a Litestream replica brings back every message and its attachment references, but not the attachment files themselves; a client would render broken images and failed downloads for anything uploaded since the last time `/data/media` was backed up some other way.
After "Compress stored media" the originals are gone from `/data/media` as well; a replica from before then opens the smaller files where it still finds them.

### Nightly verified backups

Set `COMPOSE_PROFILES=backup` (comma separated with any other profile) and run `docker compose up -d`.
The `backup` service runs `scripts/backup.py`, then `scripts/restore-drill.py`, at 03:00 UTC (`SLIMM_BACKUP_HOUR_UTC`) and keeps 14 snapshots (`SLIMM_BACKUP_KEEP`).
It needs the repo's `scripts/` directory beside `docker-compose.yml`.
Snapshots go to the `slimm_backups` volume; set `SLIMM_BACKUP_DIR` to a host path on another disk to survive losing this one.
That directory must belong to root (`sudo mkdir -p` it, or `sudo chown root:root`): the service runs as root with no right to write into another user's directory, and says so in its log when it cannot.
It writes `status.json` into `slimm_backup_status`, which the server mounts read-only and shows in Space settings, Server health as "Last verified backup".
A backup that finishes but finds database rows whose file is gone from the live volume is still drilled, and the drill decides the verdict: it passes while the mirror holds every file the database references.
Those findings are listed under `warnings` in `status.json`, and Server health shows them beside a failed drill as its likely cause.
Every run forgets the older copies in the mirror's `versions/` that no kept snapshot recorded; set `SLIMM_BACKUP_PRUNE_MIRROR=1` to forget mirrored files no kept snapshot references too, so deleted data leaves the backup disk after `SLIMM_BACKUP_KEEP` days.
A module's data file leaves it the same way once the server no longer holds the file and no kept snapshot expects it; a module uninstalled with its data kept still has its file, so its copy stays.
The server never runs a backup itself.
A connector's data volume is not part of it; docs/OPERATING.md, Backups and restore, has the command to copy one.
A failed run or a verified backup older than 48 hours alerts everyone with the Manage server permission; see docs/OPERATING.md, Admin alerts.
The same volume keeps `slimm-data.key` out: back that up apart, as above, and move it off the volume (`SLIMM_DATA_KEY_FILE`) so the server can seal its identity.

### Encrypted backups (age, optional)

The `backup`, `restore` and `litestream` services read operator-owned [age](https://age-encryption.org) files from `deploy/age/` (`SLIMM_AGE_DIR`), mounted read-only at `/age`.
The directory ignores everything in it, so a key never lands in a commit.
The `backup` and `restore` services run `ghcr.io/slim-m-org/slim-m-backup`, tagged with the same `SLIMM_VERSION` as the server.
It is python plus a checksum-pinned `age` and `age-keygen` (built natively per architecture and cosign-signed, like the server image), and the scripts themselves still come from `./scripts`.

Make a key pair on a machine that is not the server, keep the identity there (offline, in your password manager), and copy only the recipient file over:

```bash
age-keygen -o backup-identity.txt          # prints the public key; keep this file off the server
age-keygen -y backup-identity.txt > deploy/age/backup-recipients.txt
```

Then set `SLIMM_BACKUP_AGE_RECIPIENTS=/age/backup-recipients.txt` in `.env` and run `docker compose up -d`.
From the next run the database snapshot and each module data file are written as `*.age` beside a `*.age.sha256` that holds the ciphertext's digest at the moment it was written, and no plain copy of either stays on the backup disk.
The snapshot is first built in a private `.staging/` directory under the backup directory and removed when the run ends; the next run also removes what a killed run left there once it is older than six hours.
Before it is sealed, that plain snapshot gets the same checks as a restore drill against the media mirror, so a file the database references but the backup lacks fails the run, with no identity needed.
Turning encryption off again is safe: restores and the drill go by the newest snapshot, and a plain module copy replaces its encrypted one.
Old plain snapshots are not touched: the run warns about them, and you delete them once an encrypted one has been restored.
Attachments, avatars and the other media mirrors stay plain for now; they follow when stored media is sealed, and the backup is only as private as the disk it sits on until then.
Each encrypted snapshot is written with a file list beside it (`*.age.files.json.gz`) naming the files it references and their digests, which the mirror already shows, so pruning works without the identity.
Snapshots written before file lists existed hold pruning back, with a warning, until `--keep` has pruned them.

The nightly drill holds no identity, so it cannot restore.
It checks that the newest snapshot exists, that every retained `*.age` file is an age file, and that its SHA-256 still equals the digest recorded when it was written, which catches bit rot and truncation.
It does not check authentication tags.
Do that by hand, with the identity, now and then and after every change to the setup:

The identity is on the server only for the length of the drill, so run the second block straight after the first, also when the first one fails:

```bash
cp backup-identity.txt deploy/age/ && \
docker compose run --rm --no-deps backup python3 /scripts/restore-drill.py \
  --backup-root /backup --age-identity /age/backup-identity.txt
```

```bash
rm deploy/age/backup-identity.txt
```

The drill decrypts the newest snapshot and module files into a scratch directory under the backup directory, runs the usual checks, and removes the scratch.
A real restore is the same flag on the restore service, with the server stopped:

Add `--force` over an existing database, and remove the identity again with the second block:

```bash
cp backup-identity.txt deploy/age/ && \
docker compose run --rm restore --age-identity /age/backup-identity.txt
```

```bash
rm deploy/age/backup-identity.txt
```

`--before-migration N` works too; it decrypts every retained snapshot to read its migration, so give it time.
`--list` shows plain snapshots only.

The identity never has to stay on the server for the backup service: it only encrypts.

#### Litestream with age

Litestream is held on 0.3.x, the last line with age (0.5 dropped it), and the pin has a note beside it in `docker-compose.yml`; `scripts/lib/test_litestream_age.py` fails if the tag leaves 0.3.x or loses its digest.
Unlike the backup service, the sidecar must be able to decrypt: it reads its last segment at every start, so its identity file lives on the host, and encryption protects a bucket holder but not someone who holds the host.
Use a key pair of its own, not the offline backup identity:

```bash
age-keygen -o deploy/age/litestream-identity.txt
age-keygen -y deploy/age/litestream-identity.txt > deploy/age/litestream-recipients.txt
```

Turning it on starts a new replica, because Litestream cannot encrypt an existing generation in place and a plain generation would never open with the identity.
In `.env`, give the replica a new path that ends in `-age` and name both files:

```text
LITESTREAM_S3_PATH=slimm-age
LITESTREAM_AGE_RECIPIENTS_FILE=/age/litestream-recipients.txt
LITESTREAM_AGE_IDENTITY_FILE=/age/litestream-identity.txt
```

The sidecar refuses to start when age is on and the path does not end in `-age`, when the path ends in `-age` and age is off, and when the newest generation under the path cannot be opened with the identity (it is plain, or encrypted to another key).
That last check restores the replica once into a scratch file on the data volume, so a first start against an existing `-age` replica takes as long as a restore.
The old plain path stays in the bucket until you delete it, so keep it until the new replica has a healthy generation (`docker compose ps` shows `healthy`) and you have restored from it once with `litestream restore` and the identity.
`.env` itself is not encrypted: the identity file protects the bucket, not the host.

### `scripts/backup.py` and `scripts/restore-drill.py`

These two scripts are the "some other way", and they complement Litestream rather than duplicate it: Litestream is continuous, off-host replication of the database file alone, while these are a periodic snapshot of the database *and* the attachment/avatar bytes together, plus a drill that actually restores and checks one.
Run both if you can; either alone leaves a gap the other closes.

Both are plain-stdlib Python (no pip install).
The server image is distroless and has no interpreter to exec into, so run them through the `backup` service, which already mounts the data volume read-only, the repo's `scripts/` and the backup directory:

```bash
docker compose run --rm --no-deps backup python3 /scripts/backup.py \
  --backup-root /backup --database-path /data/slimm.db \
  --media-dir /data/media --modules-dir /data/modules
```

`--no-deps` matters before an upgrade: without it compose first brings the `server` service up to date, which is the upgrade you wanted the backup to come before.
The backup lands wherever `SLIMM_BACKUP_DIR` points, or in the `slimm_backups` volume.

A plain `docker run` works too, but the volume is not called `slimm_data`.
Compose prefixes it with the project name, usually the directory, so it is `slim-m_slimm_data`; `docker volume ls` shows yours.
Given a name that does not exist, Docker creates an empty volume and the script stops with `no database at /data/slimm.db`.

Modules that keep structured data have one small SQLite file each, in `--modules-dir` (default `$SLIMM_MODULES_DIR`, else a `modules` directory beside the database, which is `/data/modules` here), so the command above already finds them.
Each is copied with `VACUUM INTO` as well, to `/backup/modules/<module id>.db`; that mirror holds the latest copy of each file, taken moments after the database snapshot rather than in the same transaction, and a file that cannot be copied makes the run exit non-zero.

It takes a `VACUUM INTO` snapshot of the database (a consistent point-in-time copy SQLite produces from inside its own read transaction, safe to take while the server keeps writing through WAL - it does not need the server stopped, and the source volume above is mounted read-only on purpose) and mirrors every attachment and avatar file referenced by that snapshot into `/backup`.
The space banner and icon, profile banners, call tile pictures, the pictures of linked accounts and the originals kept beside compressed photos are mirrored the same way.
Previews are not: the server makes them again on demand.
Each file is checked against the size and sha256 the snapshot recorded for it: a plain attachment's own name, a sealed file's ciphertext digest, or the row the server keeps for each avatar, banner and icon.
A mirrored file that still matches is never re-copied, one that was truncated or has rotted is replaced from the live copy, and a live file that does not match is never copied over the mirror's copy.
The live copy of a file the mirror already holds is still read and checked, so damage on the live volume is reported while the mirror keeps the good copy.
The server rewrites some files under the same name (an avatar replaced, or a sealed attachment deleted and uploaded again), so the copy a newer backup replaces moves to `/backup/versions`, named by its own sha256, and every older snapshot still restores the bytes it recorded.
A picture from before the server recorded it is compared with the mirror's copy each run, and one that differs is reported rather than copied over it until the server records the picture, at startup or in its hourly sweep.
A file the server changes during the run is looked up in a second snapshot, which replaces the first when the change was real.
Checking reads every mirrored attachment and its live copy once per run.
A run that finishes but finds database rows with no file behind them, or a damaged live file, exits 3, where a run that could not back something up exits 1.
With encryption on, exit 4 means the backup was written but the check found files it lacks.
Nothing is deleted from the mirror's attachments and avatars by this script unless you pass `--prune-mirror`, and every copy is an independent one (never a hardlink to the live file) - a backup that could still be corrupted by whatever corrupts the original is not a backup.
Pass `--keep N` to prune older database snapshots; every run removes the versions no retained snapshot references, and `--prune-mirror` the mirror files too.
Run it on a schedule (cron, systemd timer) the same way you would Litestream.

Then actually restore what you just backed up and check it, rather than trusting that a backup that has never been restored is one:

```bash
docker compose run --rm --no-deps backup python3 /scripts/restore-drill.py --backup-root /backup
```

It copies the newest snapshot to a fresh scratch path, runs `PRAGMA integrity_check` on that standalone copy, then checks that every attachment the database references exists in the mirror *and* that the file's real, recomputed sha256 actually matches the one the snapshot recorded (not merely that a same-named file exists), the same check for every avatar, banner, icon and kept original the server recorded a digest for and an existence check for the rest, then runs `PRAGMA integrity_check` on every module data file in the mirror.
A snapshot too damaged to query is reported as a failed integrity check rather than a traceback, and the later checks are skipped.
The scratch copy is deleted when the run ends; `--keep-scratch` keeps it, and a directory given with `--scratch-dir` is always yours.
A default copy a killed run left behind is removed by the next run once it is six hours old, unless that run uses `--keep-scratch` or `--scratch-dir`.
It prints exactly what is missing or corrupt and exits non-zero if anything is, which is the property a restore drill exists for.
Run it after every backup, or at least on a schedule of its own - a backup nobody has restored is a guess.

### Restoring a backup

Restoring is one command into an empty data volume, with the server stopped:

```bash
docker compose down && \
docker compose run --rm restore && \
docker compose up -d
```

Once the server has sealed something with its data key, this is refused; use the command with the key below, which adds `--data-key-file /key --skip-key-check`.

`restore` is a service that only ever runs by hand.
It checks the backup the way the drill does and restores nothing if that fails, then places the newest snapshot as the database with every file it references, owned by the server's user.
On a new machine that is the whole procedure after cloning the repo and bringing your `.env` and `SLIMM_BACKUP_DIR` across; on 2026-11-19 it took 36 seconds from `down` to a healthy restored server for a small deployment.
The restored server has the same five words as the old one, because its identity is in the database, so no client warns.

It refuses a volume that already holds a database.
To roll an existing deployment back, add `--force`, which moves the current database aside as `slimm.db.before-restore-<time>` instead of deleting it; remove that file once you are sure.
Module data files are replaced the same way, each kept as `modules/<id>.db.before-restore-<time>`.
A data key file that differs from the one on the volume replaces it the same way, and the old one is kept as `slimm-data.key.before-restore-<time>`.
An attachment the volume already holds is left alone, so a rollback copies only what differs.
`--force` refuses while the server still has the database open: run `docker compose down` first.
`--db-snapshot /backup/db/<name>` picks a snapshot other than the newest, and `--list` prints them all with the migration each is at.

**When the backup lacks a file.**
The restore stops, names each file, and restores nothing, unless the file is still in the volume you are rolling back, in which case that copy is kept.
`--allow-missing-files` restores the database and every file the backup does hold, and lists what it skipped; the members or the administrator upload those again.
A database that fails `integrity_check` is never restored, with or without the flag.

A backup taken by a checkout from before 2026-11-19 has no space banner or icon, profile banners, linked-account pictures or kept originals in it.
Rolling back in place with `--force` keeps the ones in the volume.
Restoring such a backup into an empty volume needs `--allow-missing-files`, and those pictures are gone.

The data key is not in the backup, on purpose.
It opens the stored two-factor secrets and, once sealed, the server's identity, so a database restored without it cannot sign as this server.
Export it from a running deployment with `docker compose exec server slimm-server export-data-key > data-key.b64`, keep the file with your other secrets, and type the checksum it prints in the app under Space settings, Server health, below the data key alert.
`restore.py` refuses a sealed database without `--data-key-file`, and checks the key against the restored database by running `slimm-server check-data-key` from the server image (`--server-image`, or `--check-data-key-with` for another way to run it).
Put the key back during a restore with:

```bash
SLIMM_DATA_KEY_FILE_HOST="$(pwd)/data-key.b64" docker compose run --rm restore --data-key-file /key --skip-key-check
```

`--skip-key-check` is needed once something is sealed, because the restore container cannot check the key; make sure the file is the key of this server.

If your deployment holds the key in `SLIMM_DATA_KEY` or `SLIMM_DATA_KEY_FILE`, add `--key-in-environment`: the file is then only checked and never copied into the data directory.
To have the key checked first, leave `--skip-key-check` off: either run the restore from a host with docker, or run the `check-data-key` command the refusal prints yourself and then repeat the restore with the flag.
Run on a host, the check runs as the key file's owner, and an unreadable key file is reported as unreadable rather than as a wrong key.
A key file the restore would copy into the data directory but cannot read is refused before anything is written.
The check passes a key an earlier start allowed with `SLIMM_DATA_KEY_ALLOW_NEW=1`, as the server does, opens the sealed profile pictures in the backup, and the restore prints what it said, including what the key cannot open.
`--skip-key-check` restores past any refusal from the check, with a warning.
A restore without the key works for everyone except members with two-factor on, and only while the identity is not sealed; see [The data key](../docs/OPERATING.md#the-data-key).

**The database snapshot is exactly as sensitive as the live database, not merely business data.**
The server's own Ed25519 identity secret (the key a client's trust-on-first-use fingerprint is derived from) lives in that same database - there is no separate identity file these scripts have to think about excluding. Until the data key is kept off the data volume it is an ordinary row; after that it is sealed under the key, so a snapshot alone cannot sign as the server, but snapshots taken before the key moved still hold it raw.
Treat every snapshot `backup.py` writes with the same care as the running deployment: not a public bucket with no access control, not attached to a bug report.
None of the scripts touches `.env` (LiveKit keys, Litestream credentials, ACME email) - those are operator secrets that never reach the database or the media volume, and are yours to back up by whatever means you already use for secrets.

## Browser clients (`SLIMM_CORS_ALLOWED_ORIGINS`)

Empty by default, and that default is the safe one: with nothing set there is no CORS layer at all, and a browser on any other origin is refused.
The desktop and mobile clients send no `Origin` header, so this setting has no effect on them whatsoever.
You only need it if you serve a web build of the client from a different origin than the API.

```
SLIMM_CORS_ALLOWED_ORIGINS=https://app.example.com,http://localhost:8099
```

Deny-by-default matters more here than it looks, and not only for a server on the public internet.
A self-host usually sits on a network your own browser can route to and the rest of the internet cannot.
An open policy would hand every page you happen to visit the ability to drive that deployment from inside the perimeter its network position was protecting it with, using your browser as the way in.
That is why `*` is refused outright rather than accepted as a shortcut, and why the list is exact origins you write down.

Malformed entries stop the server at startup with the offending value named, rather than turning into a `blocked by CORS policy` line in a browser console days later.
An origin is `scheme://host[:port]` and nothing more, so a path, a query, a fragment, or embedded credentials are all rejected.
A default port, an uppercase host, a unicode host, and a bare trailing slash are all normalized to the form a browser actually sends, so those still match.

Credentials are never allowed, whatever you set.
slim-m authenticates with an `Authorization: Bearer` header the client attaches itself; browsers never send that automatically the way they send cookies.
Credentialed mode would therefore buy nothing here while adding the ambient authority that turns one mistaken origin into a full account takeover, so the server does not send `Access-Control-Allow-Credentials` at all.

Only `authorization` and `content-type` are accepted as request headers, and only the methods the API actually serves (`GET`, `POST`, `PUT`, `PATCH`, `DELETE`) are allowed.
Preflights are answered by the server itself and cached for ten minutes.

## Voice and screen share

`SLIMM_LIVEKIT_URL`, `SLIMM_LIVEKIT_API_KEY` and `SLIMM_LIVEKIT_API_SECRET` are what tell the server it has an SFU at all.
Without them the server answers 501 for every voice request, which is a supported way to run text-only but is not what somebody who brought up the `livekit` service is asking for.
The URL must be the one clients reach from outside, not the compose-internal service name, because the server hands it to the client alongside a join token.

LiveKit's signaling channel is fronted by Caddy on the `LIVEKIT_DOMAIN` you set, so no extra port beyond 443 is needed for a client to negotiate a call.
It is plain HTTPS/WSS, so Caddy reverse-proxies it exactly like any other HTTP traffic and passes the `Upgrade: websocket` handshake through with no special configuration.

Carrying the call is separate, and needs three things open at your router or cloud firewall on top of that.
Media never goes through Caddy or port 443 at all: LiveKit's own ports are published straight through to the container.
Caddy is not, and cannot be, in that path.
Docker publishes all three; a firewall in front of Docker does not know that.

| From `.env` | Default | Carries |
| --- | --- | --- |
| `LIVEKIT_UDP_PORTS` | 50000-50003/udp | Call media. The path almost every call actually takes. |
| `LIVEKIT_TURN_UDP_PORT` | 3478/udp | STUN and TURN itself, for clients whose NAT will not do better. |
| `LIVEKIT_TCP_PORT` | 7881/tcp | The fallback for a client that cannot send UDP at all. |

All people share the media ports, so four are enough however many are in a call.
LiveKit opens as many of them as the computer has cores and advises at least one per core.

TURN's relay ports (30000-40000) are not published.
They only carry traffic between LiveKit's relay and LiveKit itself, inside its container, and a call through TURN reaches the server on 3478.

**An `.env` from before this** has `LIVEKIT_UDP_PORT_START` and `_END`, and `LIVEKIT_TURN_RELAY_PORT_START` and `_END`.
Nothing has to be done: calls use the first port of the old media range, which your router and firewall already let through, and the relay settings are ignored.
Better on a computer with several cores: set `LIVEKIT_UDP_PORTS` to the first four ports of your old range, such as `50000-50003`, which your router lets through already.
A single port is written `50000`; with `50000-50000` LiveKit does not start.
The rest of the old range and the relay range can be closed in the router, but wait until you are happy with the update: the old files need them again if you go back.

Move any of these if something on the host already holds the port.
A UniFi controller publishes 3478 for its own STUN, and a second SFU on the same box already holds 7881.
Both sides of each mapping follow the variable, so changing it in `.env` is enough.

The `livekit` service carries a Docker `HEALTHCHECK` too, same as the server and Caddy: a plain `GET /` against its own signaling port, which LiveKit answers `OK` to with no auth needed.
`docker compose ps` reports its real state, so a LiveKit that starts and then crashloops shows `unhealthy` there rather than looking identical to a working one - see "Monitoring" below for the incident this closes.

### Why so few ports are published

Docker runs a `docker-proxy` process for every published port, about 5 MB each.
Until 2026-12-26 this stack published 202 call ports, a range of 101 for media and one for TURN's relay.
On a server with 2 GB and 2 cores, 210 of these processes took about 1 GB when idle, and LiveKit was ended for lack of memory during a call with 50 people.
With shared ports there are about 10, with about 100 MB.

Measured on that server, 50 people in one call and 10 calls of 5 with a shared screen each, twice:

- Over UDP and TCP, the shared ports lost at most 0.05% of the packets, and nothing in most runs. The old range lost nothing.
- Delay over UDP was 0.4 to 9 ms in the middle, against 0.3 to 1 ms for the old range, on a computer that was busy with other work.
- The old range was full at 50 people, because LiveKit opens two ports for each. Shared ports do not have that limit.
- Through TURN, all 50 people in one call were too much for two cores: up to 6% of the packets were lost, usually less than 1%. The 10 small calls lost at most 0.6% of the sound.
  `docker-proxy` carries TURN's traffic from the container back into it, and that takes a good part of the processor. With `"userland-proxy": false` in `/etc/docker/daemon.json` the same calls lost at most 0.01% in three runs.
  It is only worth setting where many people need TURN.

### TURN does not relay to your LAN

A call member holds TURN credentials, so the question is whether they can make the relay send UDP to a private address: your router, another container, a host on the LAN.
The pinned LiveKit refuses.
Against the pinned image, `CreatePermission` for `192.168.1.1`, `172.17.0.1`, `10.0.0.1` and `127.0.0.1` all answered 403, while a public peer was accepted.
It does this by default, so the shipped config needs no egress rule.
Two things undo it: listing a private range under `turn.allow_restricted_peer_cidrs`, which you should not do, and moving to a LiveKit release that behaves differently.
Check after bumping the image by asking a TURN client for a permission on a private peer; a 403 is the answer you want.
If you ever must run a build that relays to private peers, block it on the host with a `DOCKER-USER` rule dropping UDP from the relay ports (30000-40000) to the private ranges, or add them to `turn.deny_peer_cidrs`.

### TURN/TLS needs 443 and a router that splits it by name

TURN/TLS (`turns:`) is off by default.
Plain UDP TURN on 3478 already covers ordinary home and NAT networks; TURN/TLS is only for a client on a network that allows nothing but outbound 443.

LiveKit always tells clients to reach TURN/TLS at `turns:<turn.domain>:443?transport=tcp`, whatever `tls_port` says (`pkg/service/roommanager.go` in livekit-server 1.14).
`tls_port` is only the port LiveKit itself listens on, so something on 443 has to hand TURN connections to it.
Caddy already owns 443 here, and stock Caddy cannot route a non-HTTP TLS connection by name, so TURN/TLS needs one of these in front:

- a TCP router that splits 443 by SNI, such as Traefik's `HostSNI` TCP router, nginx `stream` with `ssl_preread`, or Caddy built with the layer4 module;
- or a second public address whose 443 goes straight to LiveKit.

A `tls_port` that is reachable but not on 443 does nothing: clients never try it, gather no relay candidate, and a relay-only join times out.

It also matters on Windows.
Without a TCP or TLS relay, the Windows app keeps its TCP candidates so the `LIVEKIT_TCP_PORT` fallback still works, and those listen on the machine, so Windows may ask once, the first time a call does not connect over UDP straight away, whether to allow slim-m through its firewall; every version runs from the same path, so updates keep the answer.
With TURN/TLS configured, the app drops its TCP candidates and that prompt should not appear.

With an SNI router, the simplest setup lets the router terminate TLS and pass plain TCP to LiveKit.
Point a third DNS name at this host (`turn.example.com`, say) with no CDN proxy in front of it, route that name on 443 to the `livekit` container's `tls_port`, and add these keys under the existing `turn:` block in `LIVEKIT_CONFIG`:

```yaml
          domain: turn.example.com
          tls_port: 5349
          external_tls: true
```

If LiveKit should terminate TLS itself instead, leave out `external_tls`, mount a certificate and key for that name into the container, add `cert_file` and `key_file`, and have the router pass the connection through untouched.
The relay ports stay inside the container for TURN/TLS exactly as for UDP TURN.

The live slim-m deployment runs Traefik with the TURN router on both 443 and 5349; a relay-only browser join there connected in about 1.4 s on 2026-11-03 ([prod-voice-topology.md](../docs/prod-voice-topology.md)).

If LiveKit exits at startup with `could not resolve external IP`, that is your host's DNS, not your firewall.
Ubuntu and Fedora run systemd-resolved, whose `/etc/resolv.conf` names a `127.0.0.53` stub that does not exist inside a container, and LiveKit needs one hostname resolved to discover the address peers must reach it on.
The `dns:` block on the livekit service is there for this; point it at whichever resolvers you prefer.
Nothing else in the container uses them: that one STUN lookup is all they serve, and its target is a public Google host either way.

### Voice events for bots

`docker-compose.voice.yml` points LiveKit's own webhook at `http://server-api:8080/voice/webhook`, the server's address on the internal network, using the same `LIVEKIT_API_KEY`/`LIVEKIT_API_SECRET` pair voice already needs.
This is what lets a bot see a join, a leave or a screen share the instant it happens instead of polling the roster; see `docs/decisions/0032-voice-participant-webhooks.md`.

Nothing to generate and nothing to open at your firewall: the whole exchange stays on the internal compose network.
The one thing to know is that LiveKit only reads `LIVEKIT_CONFIG` when its container starts, not on a signal or a hot reload.
Upgrading past the release that added this line needs `docker compose up -d` to actually recreate the `livekit` service, not merely the `server` one - `docker compose up -d` after a `git pull` does this on its own, but a deploy script that only restarts `server` will not pick it up until `livekit` is next recreated some other way.

If you run LiveKit anywhere other than this compose file - a separate host, a different orchestrator - add the block yourself to your own `livekit.yaml`:

```yaml
webhook:
  api_key: your-livekit-api-key
  urls:
    - https://your-server-host/voice/webhook
```

Several servers can share one LiveKit: list each server's `/voice/webhook` under `urls`.
LiveKit sends every event to every URL, and each server skips the rooms of channels it never had.
Every server sharing it must set `SLIMM_LIVEKIT_API_KEY` to the key the `webhook:` block names, and `SLIMM_LIVEKIT_API_SECRET` to that key's secret.
LiveKit signs each delivery with that one key, and a server refuses any delivery not signed with its own key and secret, so a server given its own entry under LiveKit's `keys:` answers every delivery with 403 and never sees a join or a leave.
That shared key also lets each server mint tokens for the others' rooms, so share one LiveKit only between deployments with one trusted operator.
Each server needs its own database, never a copy of another's.
Rooms are named after channel IDs, so a server restored from another's backup has the same rooms: its calls land in the other's, and it treats the other's joins, leaves and ended calls as its own.

Until this is configured and reachable, nothing breaks. The roster (`GET .../voice/roster`, including its `is_sharing_screen`/`has_video` fields) keeps working exactly as before, `voice.activity` keeps firing, and the three named events (`voice.participant_joined`, `voice.participant_left`, `voice.screen_share_changed`) simply never do.

## Monitoring

`docker compose ps` is the first line of defense: server, Caddy and LiveKit all carry a real `HEALTHCHECK` now, so a crashlooping service shows `unhealthy` there rather than sitting behind a container that merely started.
This closes a real incident: LiveKit crashlooped for half an hour on this project's own deployment while the server's `voice enabled` log line stayed exactly as healthy-looking as ever, because that line is only the server's opinion of its own configuration, never a check that the SFU it names is actually answering.

The server's check gives a start 10 minutes, because an update can take that long, so a server still starting reads `health: starting` rather than `unhealthy`.

`GET /metrics` is the deeper answer, for anything that scrapes.
It is gated on an authenticated session holding `MANAGE_SERVER`, the same bit `/space/analytics` already gates on - there is no separate service-account or API-key concept in this server, so point Prometheus (or a plain `curl -H "Authorization: Bearer <token>"`) at it with an admin account's own access token.
It answers Prometheus text exposition format with:

- `slimm_process_resident_memory_bytes` - this process's own resident memory.
- `slimm_requests_total{class="..."}` / `slimm_requests_refused_total{class="..."}` - requests admitted and refused per rate-limit class since the process started (`write`, `read`, `upload`, `canvas`, and so on - see `Class` in `crates/slimm-server/src/ratelimit/class.rs` for the full list and what each covers).
- `slimm_websocket_connections` - currently open WebSocket connections.
- `slimm_livekit_configured` - whether this deployment has an SFU configured at all.
- `slimm_livekit_reachable` - whether the configured SFU answered the server's own last reachability probe. Present only when `slimm_livekit_configured` is `1`; a text-only deployment has nothing to be unreachable, so this line is absent rather than a misleading `0`. This is the same class of gap the `livekit` `HEALTHCHECK` above closes, from the server's point of view rather than Docker's - useful when the server and the SFU are not on the same host, or the SFU is not something this compose file runs at all.

## Your server's five words

A client pins your server's key the first time it connects and says nothing.
If the key it sees later differs, the client stops and shows five words to check with whoever runs the server.
That is you, and the words it shows are the ones your server computes from its own key.

Your copy is in the server's own log, printed once at every start:

```bash
docker compose logs server | grep "server identity"
```

The line reads `server identity; a client whose pinned key changed shows these words, so read them out fingerprint=glide hover engage snow drip` - the same five words in the same order the client shows, unquoted.
Grep for `server identity` rather than for `fingerprint`: the field name and its `=` are separated by terminal colour codes, so a grep for `fingerprint=` matches nothing even though the line is right there.
Read it back to them over something neither of you is worried about: in person, or a call you placed.
Not the connection they are asking about, and not a message that arrived through it - an attacker sitting in the middle of that connection can rewrite both halves of the conversation.

It is public information by construction.
Every client that connects is handed the key this is derived from, so there is nothing to protect here: the only thing that matters is that the copy reaching the joiner did not travel through the connection they are checking.

The code is stable for the life of the deployment, and it changes only if the identity row in the database is lost or replaced - restoring an older backup that predates it, say, or starting over with a fresh database on the same address.
When that happens every client that already pinned the old one refuses to continue until a human acknowledges the change, which is the alarm working, not a bug.
Tell your members before you do anything that would cause it.

## Custom emoji, and importing them in bulk

**slim-m ships no emoji of its own.**
There is no bundled set, no default pack, and nothing is fetched from anywhere at startup or on first run.
A deployment has exactly the emoji somebody put into it, which means the images are yours to supply and yours to be sure you have the rights to distribute to everyone on the deployment.
Most emoji packs you can download are somebody's copyrighted artwork under a licence worth reading first.

Anyone with MANAGE_SERVER can upload them one at a time from the client.
For seeding a new deployment, the server binary takes a whole directory at once:

```bash
docker compose run --rm -v /path/to/your/emoji:/emoji:ro server import-emoji /emoji
```

That reuses the `server` service's environment and its `slimm_data` volume, so it writes to the same database and the same media directory the running server reads.
It is safe to run while the server is up.
The container runs as an unprivileged user, so the directory you mount has to be world-readable, and mounting it `:ro` is enough because the import only ever reads from it.
Running the binary directly instead of through compose works the same way: it reads the same `SLIMM_DATABASE_PATH` and `SLIMM_ATTACHMENTS_DIR` the server does, so point those at the deployment and give it a directory.

Each file becomes one emoji named after its filename, minus the extension, lowercased, with spaces and dashes turned into underscores and anything else dropped.
`Big Smile.png` becomes `:big_smile:`, and so does `big-smile.png`.
That is the same normalisation an upload through the client goes through, so a bulk-imported emoji is indistinguishable from an uploaded one afterwards.

What is left has to fit in 32 characters, and that is worth checking a downloaded pack against before you point the import at it, because long descriptive filenames are the norm in one.
A name that does not fit is refused rather than shortened: a truncated name is one that two files can quietly end up sharing, and the report telling you about it is better than an emoji you did not name appearing under a name you did not choose.

You get a line per file and a summary:

```
!!!.png           refused, the filename leaves no usable name (a-z, 0-9 or _)
Big Smile.png     imported as :big_smile:
README.txt        refused, not a supported image, whatever the extension claims
nested            refused, not a regular file, and the import does not recurse
party-parrot.gif  imported as :party_parrot:
2 imported, 0 unchanged, 0 skipped, 3 refused, 0 over the limit
```

Running it again over the same directory reports the two as unchanged and does nothing else:

```
!!!.png           refused, the filename leaves no usable name (a-z, 0-9 or _)
Big Smile.png     unchanged, :big_smile: already has these bytes
README.txt        refused, not a supported image, whatever the extension claims
nested            refused, not a regular file, and the import does not recurse
party-parrot.gif  unchanged, :party_parrot: already has these bytes
0 imported, 2 unchanged, 0 skipped, 3 refused, 0 over the limit
```

What it accepts, and what it will not:

- PNG, JPEG, GIF and WebP, decided by reading the first few bytes of each file rather than by trusting the extension.
  A zip named `.png` is refused, and so is an SVG, which is a script that renders rather than an image.
  A PDF is refused here too, even though the server does accept one as a message attachment: an emoji is drawn inline at the size of a word, and that is a narrower thing than a file somebody downloads.
- One megabyte per file, which is already generous for something drawn at about the size of a line of text.
- Thirty-two characters of name, counted after normalising and without the extension.
  `blobcat_happy_extremely_pleased_indeed.png` is refused with `the name is 38 characters, over the 32 character limit`, which is a different line from the one a filename with no usable characters at all gets, so you are never sent looking for an illegal character that is not there.
- Five hundred emoji per deployment.
  Every client fetches the whole list to render `:shortcode:` at all, so this is a real ceiling and not a soft one.
- The directory you name and no deeper.
  A subdirectory is reported rather than descended into, because a nested pack is how two files quietly end up claiming the same name.

Re-running the same import is safe and is the expected way to add to a pack later.
A file whose emoji already exists with those exact bytes is reported as unchanged and nothing happens.
A file whose name is already taken by a *different* image is skipped, and the image your members already recognise stays exactly as it is.
Changing an emoji's picture is deliberately an explicit act: delete it in the client, then import again.

If the deployment hits the five hundred limit part way through, the emoji imported up to that point stay imported, and every file that did not fit is listed as over the limit.
A file that did not fit leaves nothing behind: both the limit and the name are checked before the image is stored, so a refused file writes no bytes into the media directory and no row into the database, and there is nothing to clean up afterwards.

The command exits non-zero if any file in the directory did not end up as an emoji, so a script notices, and the report above it says which files and why.
A pack folder with a `README` or a `LICENSE` in it will therefore exit non-zero on a run that was otherwise fine, with those files named as the reason.

## Storage, and the ceiling you should set

Attachments and custom emoji are files under the media volume, not rows in the database.
There is no per-account quota and there is no ceiling unless you set one:

```
SLIMM_MAX_TOTAL_ATTACHMENT_BYTES=2147483648
```

That is 2 GiB, which the `.env.example` in this directory ships with.

**A single attachment has its own, separate ceiling.**
The message-attachment allowlist covers images, PDF, mp4 and webm video, mpeg/ogg/wav audio, zip and gzip archives, and plain text (source files, logs, csv, json, yaml, sniffed by content rather than by extension - see `crates/slimm-server/src/media/content_type.rs` for the exact rules).
`SLIMM_ATTACHMENT_MAX_BYTES` bounds any one of those, and it defaults to 1 GiB, which covers most video and long recordings.
Lower it if you want a tighter per-upload cap:

```
SLIMM_ATTACHMENT_MAX_BYTES=104857600
```

That is 100 MiB, an example rather than a recommendation - the same "the right number is your disk, not a guess" reasoning as the total ceiling above applies here too.
The server streams each upload to disk as it arrives rather than buffering it whole, so this ceiling bounds disk use, not the memory one upload costs the process.
Raising it does not raise `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES`; the two are independent, and a single-upload ceiling large enough for video with no deployment-wide ceiling at all is a real, if unusual, choice.
Set it from the volume you actually gave the stack, leaving room for the database to grow.

The default is no ceiling, and that is deliberate rather than an oversight: the right number is the size of your disk, and a guess would either refuse a legitimate upload on a large volume or do nothing on a small one.
Leaving it unset is a supported choice if you would rather watch the volume yourself.

Two things worth knowing about what it does and does not cover.

**It counts attachments and custom emoji, not avatars.**
An avatar is one file per account, overwritten in place, so the total is already bounded by your member count times 2 MiB and no upload can grow it.
They are not rows in the table the ceiling sums, so counting them would need a second mechanism to bound something already bounded.

**Past the ceiling an upload is refused with 507, not 413.**
That distinction exists so a screenshot tells you whose problem it is: a 413 means the sender's file is over the per-upload limit and they should send a smaller one, and a 507 means the volume is full and it is yours.
The refusal happens before any bytes are written, so nothing is left behind to clean up.

An uploaded file that never gets attached to a message is reclaimed by a sweep that runs hourly, two hours after the upload.
A deployment sitting at its ceiling therefore recovers as that sweep works through the backlog, and refuses uploads until it does.

Related, and stated elsewhere in this file but worth repeating here: **Litestream replicates the database only.**
A restore gives you messages and their attachment references, not these bytes. Back the media volume up separately.

## GIF search (optional, off by default)

Unset, a self-host has no GIF search at all: no button anywhere in the client, and the three proxy routes answer 501.
Set both variables to turn it on:

```
SLIMM_GIF_PROVIDER=tenor
SLIMM_GIF_API_KEY=your-key-here
```

`SLIMM_GIF_PROVIDER` is `tenor` or `klipy`, case-insensitively; anything else fails the server at startup, so a typo is caught before anyone notices the button is simply missing.
Tenor's key comes from Google's API console, free; Klipy's from klipy.com.

**Every search, every thumbnail, and the eventual pick all go through this server, never straight from a client to the provider.**
That is the reason this is proxied at all rather than a client-side integration: a client hitting Tenor or Klipy directly would hand it every member's own IP address and everything they typed to find a GIF.
A search result's own token is opaque and expires after a few minutes - never the provider's id or a raw CDN URL - so nothing about displaying results or picking one ever depends on a client learning where the provider actually stores anything.

Picking a result downloads the full image through this server and stores it exactly the way an uploaded attachment is stored: content-addressed, sniffed rather than trusted, checked against both `SLIMM_ATTACHMENT_MAX_BYTES` and `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES` above.
A GIF a member picks is an ordinary attachment from that point on, with no further dependency on the provider or the search that found it.

## Rate limiting, and the one setting you need behind a proxy

The server limits requests per caller with token buckets.
An authenticated caller is keyed by account, so a limit follows them across devices and networks rather than being shed by reconnecting.
Everyone else is keyed by address.

That second half is where a reverse proxy causes a problem, and it is worth understanding before you decide.
The server sees the TCP peer, and behind a proxy the peer is always the proxy, so without any configuration **every unauthenticated caller in the world shares one bucket**.
The password bucket is a burst of five and then one attempt every six seconds, so a single client making one request a second keeps it permanently empty and nobody can sign in.
It also fires by accident when several of you sign in together.

The fix is to tell the server how many proxies you run:

```
SLIMM_TRUST_PROXY_HOPS=1
```

Behind the Caddy in this directory, with nothing in front of it, that is `1`.
Behind a CDN or a tunnel it is `2`, but only with the extra step in the next section: the number alone does not do it.

**Leave it unset if the server is exposed directly**, and do not guess.
The two ways of getting it wrong are not equally bad.
Too low keys every unauthenticated caller together, which is the problem above: annoying, and self-inflicted only.
Too high reads an address the *client* chose, so any caller can mint themselves an unlimited number of buckets, and the limit stops existing.
That is why the default is zero and why this is not inferred: nothing in a request distinguishes a proxy you run from one you do not.

The header is also believed only from a peer in `SLIMM_TRUSTED_PROXIES`, which defaults to loopback and the private ranges, where Caddy sits.
A request that reaches the server from anywhere else is keyed by its own address, whatever header it carries.

The header is read from the right, which is what makes a correct setting safe.
A proxy appends the address it saw, so the rightmost entry is the one your own proxy wrote; a caller can prepend as much as they like and never reach it.

Caddy has no built-in per-IP rate limiting, so this cannot be solved in the Caddyfile instead - that needs a third-party module and a custom Caddy build.

### Behind a CDN or a tunnel

Caddy ignores a `X-Forwarded-For` it receives from a peer it has not been told to trust, and sends the server only the address it saw itself.
So with a CDN (Cloudflare proxied DNS, say) or a tunnel (Cloudflare Tunnel) in front of Caddy and nothing else changed, the server sees the CDN's address for every caller, and `SLIMM_TRUST_PROXY_HOPS=2` does not help: every unauthenticated caller is still in one bucket.
Tell Caddy which peers to trust, in the global block at the top of `deploy/Caddyfile`:

```
{
	email {$ACME_EMAIL}
	servers {
		trusted_proxies static 173.245.48.0/20 103.21.244.0/22
	}
}
```

List the ranges your CDN publishes (Cloudflare keeps its own at `cloudflare.com/ips`), or for a tunnel the address range of the network `cloudflared` reaches Caddy from, such as the compose network.
List only those: anything you trust here can set the address the server rate limits on, so a range wider than the CDN or tunnel reopens the bypass.
Then set `SLIMM_TRUST_PROXY_HOPS=2`, because Caddy now forwards `<caller>, <the CDN or tunnel>` and the server reads from the right.
With two callers behind the same CDN, each lands in its own bucket; this was checked against a live Caddy and server, and with the Caddyfile left alone both callers shared one.
`client_ip_headers CF-Connecting-IP` is not needed: the server reads `X-Forwarded-For` only.

## Reverse proxy upload timeouts

If you run your own proxy, its read timeout must be at least 30 minutes, because an upload is one request that can take minutes on a slow uplink; Traefik defaults to 60 seconds and answers 502.
Traefik, Caddy and nginx settings are in [docs/OPERATING.md](../docs/OPERATING.md#reverse-proxy-timeouts-for-uploads).
Files over 4 MiB already go as resumable sessions, in parts sized to the link's measured speed and at most 16 MiB.

## Moderating a member, and what "remove from Space" really is

Two tools sit between deleting a message and deleting an account.

A **timeout** takes away sending, reacting, attaching files, and joining or speaking in voice, for a set time.
It takes away nothing else: the member keeps reading, and keeps seeing every channel they could see before.
It lapses on its own at its deadline, with nothing needing to run on time for that to happen, and a moderator can lift or shorten it early.
Issuing one needs the KICK_MEMBERS permission.

A **removal** ends their access to the deployment.
Every live session is revoked, signing in stops working, invites they had handed out are revoked, and they stop appearing in the member list.
Issuing one needs BAN_MEMBERS, and it is reversible: readmitting them restores the right to sign in, though their devices all sign in again rather than resuming.

Two things about a removal are worth being plain about, because the word undersells one and oversells the other.

**It is a ban in behaviour, not a kick.**
There is no membership row to delete here - one deployment is one community, and holding an account *is* membership - so a removal has to be a standing refusal recorded against the account.
A version that only closed today's sessions would be undone by signing in again.

**It does not stop the same person making a new account** on a Space whose join policy is `open`.
Nothing short of identity verification would, that is well outside what a self-hosted friend group can or should do, and the honest answer is to say so rather than imply a guarantee that is not there.
If that matters to you, set the join policy to `invite`.

Everything a removed member wrote stays exactly where it is, still attributed to them.
Removing somebody is not a reason to rewrite a conversation other people were part of.
Anonymizing their content is what *deleting an account* does, which is a separate and heavier act that the account's own holder chooses.

Neither tool can be used on yourself, nor on a member whose permissions your own do not already include - so holding KICK_MEMBERS is not a way to silence the administrators one at a time.
The last remaining administrator cannot be removed at all.

## Web client image (`slim-m-web`)

The stack serves the browser client at `https://<SLIMM_API_DOMAIN>/app/`, from the `web` service.
The bare address, an invite link's page and the account link pages then offer "Open in web" beside "Open in app".
The image is `ghcr.io/slim-m-org/slim-m-web`: nginx plus a release web build, signed with cosign like the server image.
A server release tags it with the same version as the server, so `SLIMM_VERSION` updates both together.
A client merge to `main` moves its `latest`.
`curl https://<SLIMM_API_DOMAIN>/app/version.json` names a build once it is serving.

Cost, measured on amd64: the image is 50 MB to download and 176 MB on disk.
The idle container uses 4 MB of memory; its limit is 128 MB.

**To switch it off,** set `SLIMM_WEB_CLIENT=0` in `.env` and run `docker compose up -d`.
No `web` container runs, `/app/` answers 502, and the pages offer the apps only.
Compose still downloads the image.
Remove the line, or set it to `1`, to bring it back.

**Your own proxy instead of Caddy:** send `/app` and everything under `/app/` to `web` on port 8080, and every other path to `server` on port 8080.
Match `/app` as a whole segment, so that no other path that begins with those letters goes to the web client.
In Caddy that is `path /app /app/*`, in nginx `location = /app` with `location /app/`, in Traefik ``Path(`/app`) || PathPrefix(`/app/`)``.
Without that rule nothing breaks: `web` runs unused and the pages offer the apps only.

A web client on the same origin as the API needs no `SLIMM_CORS_ALLOWED_ORIGINS`.
Voice and the microphone need the page to be `https` (or `localhost`).
The service carries the `com.centurylinklabs.watchtower.enable` label, so a host running Watchtower with label filtering follows `latest` for the web client the way it does for the server.

An open tab notices a redeploy by itself: the page polls `version.json` every few minutes and when the tab regains focus, and offers a "New version available" pill.
Reloading is always the person's own click, so nothing half-typed is lost.

### Rolling the web client back

The web image has no database, so rolling it back is only a pin.
Set `SLIMM_VERSION` in `.env` to the last good version and run `docker compose up -d`.
Watchtower re-pulls the tag a container already runs and a version tag never moves, so the pin holds until you clear the variable.
That variable also pins the server, so read [If an upgrade goes wrong](#if-an-upgrade-goes-wrong) first: the server half of a rollback has a database in it.
To roll back only the web client, give the `web` service its own pin instead of the shared variable.

### Owner: switching the live host from the hand-copied bundle

This is a one-time change on the host, and CI does not make it.
The host currently unpacks a hand-built tarball into an nginx container through a bind mount.

1. In the host's `docker-compose.override.yml`, replace that nginx service's `image:` with `ghcr.io/slim-m-org/slim-m-web:latest` and delete its bind mount of the unpacked bundle.
2. Add the label `com.centurylinklabs.watchtower.enable: "true"` if the host's Watchtower runs with label filtering.
3. Point the Traefik service at port 8080 instead of 80, since the image runs unprivileged. Keep the router rule as it is. It strips `/app` today and the image answers either way, so nothing about routing changes.
4. `docker compose pull web && docker compose up -d web`, then open the app and check `curl -s https://<host>/app/version.json` names a build id.
5. Delete the old unpacked bundle directory once the new container has served a day.

## Container hardening

Every service runs with a read-only root filesystem, all Linux capabilities dropped and `no-new-privileges`, set once in the `x-hardened` block at the top of `docker-compose.yml`.
What must be written is a volume or a tmpfs: the server writes under `/data`, Caddy under `/data` and `/config`, and the server, Caddy and the web image get a small `/tmp`.
Caddy keeps only `NET_BIND_SERVICE`.
Every service also has a core limit of 1, so a crash leaves no copy of its memory on the host ([Crash dumps](../docs/OPERATING.md#crash-dumps)).
Litestream runs as uid 65532, the user the server image runs as, because the database files belong to that user and root without capabilities cannot write beside them.
Its config and health script are the two files in `deploy/litestream/`, mounted read-only.
If you add a service or an overlay of your own, merge the same block in (`<<: *hardened`) and give it the volume or tmpfs it writes to.
`docker inspect <container>` shows `ReadonlyRootfs` and `CapDrop` for each.

## Networks

Compose creates two networks.
`default` is the ordinary bridge with a route out.
`internal` is marked `internal: true`, so it has no route out of the project at all.
The server, the listener and LiveKit all join `internal` and use it for the hops between them: the server's room and roster calls to LiveKit (`livekit-api`), LiveKit's webhook back to the server (`server-api`) and the server's call to the listener (`listener-api`).
Those names exist only on `internal`, so that traffic never crosses `default`.

Each of the three also stays on `default`, because each needs something outside:

- The server reaches link previews, GIF search and the push relay.
- LiveKit publishes its media ports and looks up its public address over STUN.
  Docker decides by chance which of the two networks becomes `eth0`, and LiveKit's TCP fallback works only on its first interface, so the overlay's entrypoint names the interface with the route out.
  Before that, about half of all starts had a dead `LIVEKIT_TCP_PORT` (2026-12-26: with `internal` as `eth0` it failed 6 times out of 6, otherwise it worked 10 times out of 10).
- The listener downloads its speech model once, and joins calls: LiveKit offers call media on `default` only.

The video transcoder is on `internal` alone, as `video-transcoder-api`: it needs nothing outside.
The voice bridge, when it runs, is on both as well: the server reaches it at `voice-bridge-api` on `internal`, and its UDP port is published on `default`.

Caddy is on `default` only: it publishes 80 and 443 and reaches the server and LiveKit's signalling port there.
The connectors overlay adds its own egress network to the server and leaves `internal` alone.
Leave the listener on `default`: without it, it can no longer join calls.
LiveKit could offer media on both networks, but only by telling every caller its private container addresses too.

A deployment that already set `SLIMM_LISTENER_URL=ws://listener:9400` or `SLIMM_LISTENER_LIVEKIT_URL=ws://livekit:7880` keeps working, because the service names still resolve on `default`.
Move them to `listener-api` and `livekit-api` to put those hops on `internal`.

## Plain http and HSTS

The server itself only speaks plain http, so it takes the word of your reverse proxy about whether a request arrived over https: the `X-Forwarded-Proto` header, believed only from a peer in `SLIMM_TRUSTED_PROXIES` and only when `SLIMM_TRUST_PROXY_HOPS` is above zero.
Caddy, Traefik and Cloudflare all set it.
A response to an https request carries `Strict-Transport-Security: max-age=15552000` (six months, no `includeSubDomains`, no `preload`).

A request that reaches the server over plain http from outside your local network logs a warning (at most every ten minutes) and opens a "Plain http" alert for administrators in Server health.
Loopback, private LAN ranges, link-local, unique-local IPv6 and `100.64.0.0/10` count as local, and so does a request addressed to a local name such as `nas.lan` or a private IP.
The server does not refuse these requests yet.
If you see the alert behind a proxy, check that `SLIMM_TRUST_PROXY_HOPS` matches the number of proxies and that the proxy forwards `X-Forwarded-Proto`.

If `SLIMM_LIVEKIT_URL` or `SLIMM_LISTENER_LIVEKIT_URL` is a cleartext address to a public host (`ws://` or `http://`), startup logs a warning that names the variable.
A later release will refuse to start on it.

## Verifying the images

Release images (`slim-m-server`, `slim-m-web`, `slim-m-backup`, `slim-m-voice-bridge`, `slim-m-video-transcoder` and `slim-m-supervisor`) are signed with cosign in keyless mode, so there is no key to download.
The signature names the GitHub workflow that built the image, and that name includes the repository's owner.
The project moved from `NC1107/slim-m` to `Slim-m-org/slim-m`, so an image signed before the move carries the old owner and one signed after carries the new one.
Accept both:

```
cosign verify \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github\.com/(NC1107|Slim-m-org)/slim-m/\.github/workflows/(release|web-image|backup-image|voice-bridge-image|video-transcoder-image)\.yml@refs/' \
  ghcr.io/slim-m-org/slim-m-server:<version>
```

Swap in `slim-m-web`, `slim-m-backup`, `slim-m-voice-bridge`, `slim-m-video-transcoder` or `slim-m-supervisor` for the other images, and `ghcr.io/nc1107/...` for an image published before the move.
The continuous `main` and `latest` tags of `slim-m-server` are not signed; only release versions are.

## Files

- `docker-compose.yml` (repository root) - the stack itself.
- `docker-compose.voice.yml` (repository root) - the voice overlay: LiveKit and its Caddy site.
- `docker-compose.video-graphics.yml` (repository root) - gives the video transcoder this machine's Intel graphics.
- `deploy/Caddyfile` - routes the API domain through Caddy, terminating TLS, with `/app/` to the web client.
- `deploy/try.yml` - a trial on one computer, at `http://localhost:8080`.
- `deploy/caddy-voice/livekit.caddy` - LiveKit's signaling domain, mounted only by the voice overlay.
- `deploy/.env.example` - every variable the compose files read, with safe defaults and comments.
- `scripts/backup.py`, `scripts/restore-drill.py`, `scripts/restore.py` - backup, the check that it restores, and the restore.

## Upgrading

The server image is `${SLIMM_VERSION}` in `docker-compose.yml`, so upgrading or pinning it is bumping `SLIMM_VERSION` in `.env`, never editing `docker-compose.yml` itself (see the note above).
Caddy, LiveKit, and Litestream are hardcoded tags in `docker-compose.yml`; bump those directly and run `docker compose up -d` again.
Newer patches are at hub.docker.com for Caddy and Litestream and at github.com/livekit/livekit/releases for LiveKit.
The named volumes (`slimm_data`, `caddy_data`, `caddy_config`, `slimm_backups` and the rest) are untouched by an image swap.

The whole upgrade, in order:

```bash
docker compose run --rm --no-deps backup python3 /scripts/backup.py \
  --backup-root /backup --database-path /data/slimm.db \
  --media-dir /data/media --modules-dir /data/modules && \
git pull && \
nano .env
```

Set `SLIMM_VERSION` to the release you run (required), save, then start it:

```bash
docker compose up -d --remove-orphans
```

**The compose files and the image go together.**
`git pull` brings the compose file that matches the newest image, and settings it passes can stop an older image from starting: a server before 0.100.0 under today's file exits with `SLIMM_PUSH_RELAY_URL is not a valid URL: ""`.
So when you pin an old `SLIMM_VERSION`, also check out that release's tag (`git checkout server-v0.90.0`).

The server applies every migration it is missing on its first start, however many releases you skipped.
On 2026-11-19 a 0.30.0 deployment went straight to 0.113.0, 154 migrations, in a few seconds, with its messages, attachments, avatars and signed-in sessions intact.

**The web client now starts by default.**
`docker compose up -d` starts `web`, restarts Caddy to read its new file, and serves the client at `/app/`.
A `COMPOSE_PROFILES=web` line may stay or go.
If you added an `/app` block to `deploy/Caddyfile` yourself, `git pull` refuses to overwrite it: run `git checkout deploy/Caddyfile` first, since the file now has the rule.
To stay without it, see [Web client image](#web-client-image-slim-m-web).
The web image of a new release appears some minutes after the server's.
Until then compose builds one from the newest web client (`deploy/web-newest/Dockerfile`), so the server's update goes on.
`docker compose pull web && docker compose up -d` fetches the release's own later.
If the web client ever holds up an update, for example on a full disk, `docker compose up -d server caddy` updates the server without it.

**Upgrading files from before 2026-12-26, calls use fewer ports.**
An `.env` you leave alone keeps working, see [Voice and screen share](#voice-and-screen-share) for the better setting.
Two setups of your own need a change:

- An override that takes the listener off `default`: remove it, or captions and other listening stop, because LiveKit offers call media on `default` only now.
- An own `LIVEKIT_CONFIG` with `port_range_start` and `port_range_end`: LiveKit then opens ports that are no longer published.
  Replace the two lines with `udp_port` and the value of `LIVEKIT_UDP_PORTS`, and set that value in `.env` too, or publish your range yourself under `ports:`.

**Upgrading from before 0.66.0, voice needs one line.**
Voice moved out of `docker-compose.yml` into the overlay in that release.
An older `.env` has no `COMPOSE_FILE` line, so after the upgrade the server comes up with voice off and says only `voice is disabled`, while the old `livekit` container keeps running as an orphan.
Add `COMPOSE_FILE=docker-compose.yml:docker-compose.voice.yml` to `.env` before `docker compose up -d --remove-orphans`.

### If an upgrade goes wrong

**Rolling the image back is not enough on its own.**
Migrations run automatically on every start (`sqlx::migrate!` in `crates/slimm-server/src/db.rs`) and they are forward-only by design, with no down path.
So a newer server has already changed the database by the time you decide you want the older one, and the older one may not recognise what it finds.

Restoring a snapshot is the rollback procedure, not a last resort.
The server makes one itself before an update changes the database, kept in `/data/pre-update/` for 14 days ([docs/OPERATING.md](../docs/OPERATING.md#the-copy-made-before-an-update)); the steps below use it, or a newer backup if there is one.
The copy of an encrypted database is encrypted too, and the server needs the same data key after going back; turning encryption on or changing the key deletes the copies made before.
A server whose commits also go to a second place makes none:

1. `docker compose down` - stop writing before you copy anything.
2. Restore a snapshot taken *before* the upgrade, and name it, because the newest one may not be: `docker compose run --rm restore --force --before-migration N`, where `N` is the number in the older server's `migration N was previously applied but is missing`. See [Restoring a backup](#restoring-a-backup). Do this before step 3, since the restore command comes from the newer checkout. If the older server then names another number, run it again with that one added: `--before-migration N --before-migration M`.
3. Put `SLIMM_VERSION` back to the version that made that backup, and check out that release's tag so the compose file matches it.
4. `docker compose up -d`.

With the `backup` profile on, the nightly run keeps writing snapshots after the upgrade, so a day later the newest snapshot is already migrated and restoring it changes nothing.
`docker compose run --rm restore --list` prints every snapshot with the migration it is at; `--before-migration N` picks the newest one without migration N (give it once for each number the server has named), and `--db-snapshot /backup/db/slimm-<time>.db` names one yourself.
The nightly also prunes: with `SLIMM_BACKUP_KEEP=14` the snapshot from before the upgrade is gone after two weeks, so copy it out of the backup directory if you want a way back for longer.

An older image started on the newer database without that restore does not run: it restarts in a loop with `migration N was previously applied but is missing in the resolved migrations` in `docker compose logs server`.
Nothing is damaged by that; do the restore, or go forward again.

**Two-factor secrets are sealed on the first start of this version.**
An older server image cannot read them, so rolling the image back breaks two-factor sign-in for every member who has it on, until you either restore a backup taken before the upgrade or clear each factor with `slimm-server clear-totp <username>` so the member enrols again.
The data key (`slimm-data.key` in the data volume, `SLIMM_DATA_KEY` or `SLIMM_DATA_KEY_FILE`) must go with the database on a restore; see [The data key](../docs/OPERATING.md#the-data-key).

Which means the useful moment to take a backup is immediately *before* bumping `SLIMM_VERSION`, not on whatever schedule you otherwise run.
A backup taken after the upgrade restores you to the state you are trying to leave.

Practising this once on a copy, with `scripts/restore-drill.py`, is worth more than reading it: an untested backup is a hope rather than a plan.

Litestream is deliberately held on the 0.3.x line rather than 0.5.x.
0.5 replaced the replica format (WAL segments became LTX) and dropped age encryption, so 0.3.x is the last line that can encrypt a replica, on top of being the longer-documented, more stable config and CLI surface.
Moving to 0.5 is a replica-format migration and gives up encrypted replicas, not a tag bump.

## Logging (`SLIMM_LOG`)

The server logs at `info` by default; set `SLIMM_LOG=debug` to see per-request spans while chasing a problem.
Without a restart, an admin can instead switch Space settings, Server health, Logs to Compact or Verbose, and every line also lands in rotating files in `/data/logs` that survive a redeploy; see [docs/OPERATING.md](../docs/OPERATING.md#server-logs).
A debug span is labelled by the matched route template (`/invites/{code}`), never the filled-in path.
So an invite code, a GIF or link-preview proxy token, or a webhook token is not written to the log at any level, and a pasted debug log does not leak a credential.
