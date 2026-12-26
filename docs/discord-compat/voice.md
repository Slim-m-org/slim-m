<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Discord voice bots in a slim-m call

An unedited Discord bot joins a call here, plays sound and hears people.
Sources were read on 2026-12-22 at the versions named below; numbers say where they were measured.

## What Discord and its libraries do today

Discord's documents are `discord/discord-api-docs` at 5d4d536 (`developers/topics/voice-connections.mdx`, `opcodes-and-status-codes.mdx`).

| Point | Fact | Source |
| --- | --- | --- |
| Joining | Opcode 4 on the main gateway, answered by `VOICE_STATE_UPDATE` (with the `session_id` of the bot's `READY`) and `VOICE_SERVER_UPDATE` (token and endpoint). A full channel is answered with nothing. | "Retrieving Voice Server Information" |
| Version | 8 is recommended, below 4 is refused. discord.js, discord.py, Koe (Lavalink) and JDA all ask for 8. | "Voice Gateway Versioning"; `Networking.ts`, `gateway.py`, `MediaGatewayV8Connection.java`, `JDAInfo` |
| Address | Every library puts `wss://` in front of the endpoint itself, and each keeps a path in it. | `Networking.ts` createWebSocket, `gateway.py` from_connection_state, Koe buildWebsocketURI, `AudioWebSocket.java` |
| Handshake | Identify, Ready (`ssrc`, `ip`, `port`, `modes`), IP discovery over UDP, Select Protocol, Session Description (`mode`, `secret_key`, `dave_protocol_version`). | "Establishing a Voice Websocket Connection" and on |
| IP discovery | 74 bytes out, 74 bytes back, big endian, naming the SSRC. The address in the answer is only ever sent back in Select Protocol. | "IP Discovery"; the four libraries |
| Encryption | `aead_xchacha20_poly1305_rtpsize` is required, `aead_aes256_gcm_rtpsize` preferred; the rest ended on 2024-11-18. discord.py 2.7.1 knows only the first of the two. | "Transport Encryption Modes"; `voice_client.py` supported_modes |
| Nonce | 32 bits, counted up from a small number, in songbird from a random one, appended to the packet. Big endian in discord.js, discord.py and JDA, little endian in Koe and disgo. | `Networking.ts`, `voice_client.py`, `CryptoAdapter.java`, Koe `AEADXChaCha20Poly1305RTPSizeEncryptionMode.java`, disgo `encryption_modes.go` |
| Heartbeat | Interval from Hello; since version 8 with `seq_ack`, and the answer carries `t`. discord.py never waits longer than 5 seconds. | "Heartbeating"; `gateway.py` |
| Speaking | Opcode 5 before the first packet, and to a bot once per person with their SSRC. Five silence frames `F8 FF FE` end a stretch of sound. | "Speaking", "Voice Data Interpolation" |
| Resume | Opcode 7 with `seq_ack`; numbered messages that were missed are sent again. | "Buffered Resume" |

### End-to-end encryption (DAVE)

On Discord it is mandatory for bots: since 2026-03-01 only end-to-end encrypted calls are supported, and close code 4017 turns away a client without it.
That is a rule of Discord's server. The version is chosen by the server in Session Description, and version 0 means none.

| Library | When the server answers version 0 |
| --- | --- |
| discord.js voice 0.19.2 | Makes a `DAVESession` whose inner session is never created; `encrypt` and `decrypt` hand the packet through. |
| discord.py 2.7.1 | Makes no session at all and sends plain Opus inside the transport encryption. The `davey` package must still be installed, or it refuses to use voice, and the key `dave_protocol_version` must be present. |
| Koe 3.2.0 (Lavalink 4.3.0) | `daveProtocolInit(0)` sets a pass-through ratchet. The field defaults to 0. |
| JDA | Hands version 0 to its DAVE implementation, which passes through. The field is required. Read in the source, not run. |

So the answer here is version 0. The transport encryption stays, as between a slim-m client and LiveKit.
The sound is readable inside the bridge, as it already is inside LiveKit; v1 promises transport encryption only.

### Bots from before the change of encryption

JDA 4 and @discordjs/voice up to 0.17 know only the `xsalsa20_poly1305` modes that Discord ended on 2024-11-18, so bots such as JMusicBot 0.4.3 are silent on Discord until somebody updates them.
The bridge still takes `xsalsa20_poly1305_lite`, listed last, so a library that knows a newer mode never picks it.
The sound is sealed as well as with the others, but the packet's header is not protected at all.
Somebody between the bot and the bridge, who can change packets on their way, cannot read the sound or make up any. They can:

- put packets in a wrong order or time, or change bits of the header that say how the packet is to be read, so that sound is damaged or lost;
- make a person's sound look to the bot like another person's, by changing the SSRC;
- send a packet of the bridge back to it with the bot's SSRC. It is not played, but it can cost the call its key, and the call is then set up anew.

The bridge logs a line when a bot uses this mode. An update of the bot's library is the way out of it.

## Where it runs: a process of its own

`slimm-voice-bridge` is a small Go program in `voice-bridge/`, in its own container, off unless the operator turns it on.
design.md first had it in the server process; these are the reasons against that.

- **A crash.** The server hands out chat for everybody. A mistake in media code ends a music bot's song, not the chat. Bots reconnect by themselves.
- **A flood.** The UDP port is open to the internet. Its cost falls on a container with its own processor and memory limit, and never on the server's 512 MiB.
- **The build.** The server stays a static musl binary under its size budget (36 MiB since 2026-12-23) with nothing of WebRTC in it.

### How it joins LiveKit

| Way | Opus untouched | Build | Verdict |
| --- | --- | --- | --- |
| Rust SDK `livekit` 0.15.0 | No. `NativeAudioSource::capture_frame` takes PCM; the pre-encoded path is for video only. Every packet would be decoded and encoded again. | libwebrtc, a 148 MiB download, glibc and clang 21 (see decision 0105) | No |
| `str0m` 0.26 with our own signalling | Yes | Pure Rust, small | No: LiveKit's signalling, reconnects and migrations would be ours to write and to keep up |
| LiveKit Ingress or SIP | Partly | A further service, and Redis | No |
| Go SDK `server-sdk-go` 2.20.1 | Yes, `LocalTrack.WriteRTP` and `TrackRemote.ReadRTP` | No C. Cold build 13 s with at most 4 packages at once, largest compiler process 553 MB, static binary 21 MB (measured on the development computer) | **Chosen** |

The Go SDK is LiveKit's own and shares its WebRTC library with the LiveKit server.

## The path

```text
bot -- wss 443 --> proxy --> server / ----------------> bridge   (signalling)
bot -- UDP 50101 ------------------------------------> bridge   (sound)
bridge -- WebRTC --> LiveKit                                    (sound)
server -- WebSocket with a secret --> bridge /v1/call           (who may do what)
```

- A bot is handed the voice address as `host:port`, as Discord hands it out, and opens its voice connection at `/` on the address it already uses.
  The server takes every WebSocket handshake there for a voice connection, with or without a version in the address, and answers everything else at `/` as before.
  `/gateway/voice` still works for programs that use it.
  [operations.md](operations.md) says what a proxy needs.
- It sends Hello itself, reads Identify or Resume and checks the voice token, and only then opens a pipe to the bridge. A stranger never gets past the server on this path.
- The bridge never dials the server, and takes connections only with the shared secret. It holds no bot token, no database and no LiveKit key, only one short-lived room token per call.

### Rights

- Opcode 4 calls the native route for a join token as the bot. View, Connect, the user limit, a locked room and a module's veto are therefore the native checks, and so are the rate limits.
- The room token carries the native grants. LiveKit itself drops a track that may not be published.
- The server calls the native heartbeat for the bot every 15 seconds; it refuses and evicts when View or Connect is gone.
- A change during the call (role, overwrite, server mute, AFK room) is pushed to LiveKit by the native code. The same push goes to the bridge, which stops the bot's sound at once, publishes again when the right returns, and goes by the stricter of the two until both agree.
- When a right goes in the moment in which the bridge asks LiveKit to publish, LiveKit gives no answer. The bridge waits two seconds for one and asks again only if LiveKit still answers on the connection. LiveKit keeps the sound of the unanswered request and would give it to the next publication, which would stay silent, so the bridge takes that publication back and publishes once more. The bot is heard again after about two and a half seconds.
- LiveKit reports every second on sound that it receives. When it answers on the connection for five seconds and reports nothing, the bridge takes the sound for lost and publishes anew.
- A LiveKit that stands still answers nothing at all. Then the bridge waits, and publishes nothing: LiveKit would work through every request once it goes on, and people who are in the call can lose the bot's sound over it. A request that the SDK gave up on is taken back.
- After a stall of 15 seconds or more the SDK can take a late answer for a newer one, and the bot's connection then hangs for 15 seconds. The bridge sees LiveKit's answers on the connection on which the bot hears, publishes, and that ends it.
- Left over, on the listener's side: when a bot gets its right back while LiveKit stands still for 16 to 18 seconds, a listener built on LiveKit's Go SDK, who was in the call before, can miss the bot's new track. That happened in 2 of 61 such stalls; a listener who joins later hears the bot, and a mute and unmute brings it back for the first. The app uses another WebRTC library, and this case was not tried with it.
- While no voice lasts, the pauses between two publishes grow from half a second to 30 seconds. They start anew when the right comes back or a voice has lasted ten seconds.
- The server keeps one connection to the bridge per call. When it drops, the bridge ends that call at once, because nobody could tell it of a change any more.
- A call that broke, because the bridge or LiveKit went away, is not over for the bot. Its voice connection closes with 4014, the server sets the call up again with a new token, pausing 0.25 to 8 seconds between six attempts, and sends a new `VOICE_SERVER_UPDATE`. That is what Discord does when it moves a call to another voice server, so libraries follow it.

### Sound

- **From the bot.** The packet is opened, its header is written anew, and the Opus payload goes on as it is. There is no jitter buffer: listeners have one, and a second only adds delay.
- **Time.** Libraries stop their RTP clock during a pause. The bridge moves the clock on by the time that passed, so a song that goes on after a pause is not taken for a late packet. A mute counts as a pause too: after a short one the sound goes on in the same track, where LiveKit drops whatever looks older than the newest packet.
- **Pace.** A bot may be ahead of real time by one second of sound. What is beyond is dropped.
- **To the bot.** Each person has an SSRC of their own per bot. Slim-m clients send continuous silence where Discord's send nothing, so silent frames are dropped after five; a bot that waits for a person to stop talking depends on it.
- A bot that deafened itself, as most music bots do, is sent nothing and costs nothing.
- When it stops being deaf, the sign beside its name goes first. Only when that worked does the bridge let sound through to it, so nobody is heard by a bot that seems deaf.
- **Silence towards people.** A bot that is quiet sends nothing, and an app then counts every moment as lost sound and calls the connection unstable. So the bridge tells listeners that silence goes on, with an Opus frame of one byte every 0.4 seconds.
- **Waking discord.py.** Its reader sleeps on the UDP socket for up to 30 seconds, and after a handshake it sleeps on that socket even when the bot changes calls and opens another. Only a packet wakes it. So the bridge sends an empty, sealed RTCP receiver report after the handshake and when a call ends; without them a bot that changed calls stayed silent for 24 seconds.
- Bots hear microphones. Screen sound and the text-to-speech voice are left out.

### The UDP port

- One port for all bots, 50101 by default, next to LiveKit's range.
- `BRIDGE_PUBLIC_ADDRESS` (in `.env`: `VOICE_BRIDGE_PUBLIC_ADDRESS`) names the address that Ready tells a bot. Left empty in compose it is `SLIMM_API_DOMAIN`, which is right unless a CDN sits in front of it or bots run on a network that cannot reach the public address.
- Docker's port mapping and a router's forwarding are both fine: the bridge answers to where a packet came from.
- When a bot was told the port and nothing arrives, the bridge logs that the port seems to be closed.

## Security

- **Silence to strangers.** A packet is answered only if it is a discovery request naming the SSRC of a call that is waiting for one. SSRCs are random 32-bit numbers. Everything else is dropped without an answer, a log line or memory.
- **No amplification.** The only answer is as long as the question, and there are at most eight per handshake, to at most two addresses.
- **A return address that is proven.** A bot could name somebody else's address and have a call's sound sent there. So the port in the discovery answer is not the real one but a code made from the address and a secret, and Select Protocol has to bring it back. Libraries only copy it, so none notices. One wrong code ends the call.
- **One bot cannot send as another.** Each call has its own random 256-bit key. A packet counts only if it opens with the key of the call its SSRC names, and the header is part of what is authenticated.
- **Nothing twice.** Nonces are checked against a window, so a recorded packet cannot be played again.
- **No nonce twice, as far as Discord's protocol allows.** One key serves both directions, each side chooses its own numbers, and nothing lets the two agree on halves. So the bridge keeps away from the bot's counter. How that works, and what it leaves, is below.
- **Limits.** One call per bot, 50 calls in all, 1400 bytes a packet, sound at real-time pace, 32 signalling connections per call and 240 frames a minute on each, 25 people sent to one bot at the same time. In a call with 300 people a bot is told of all of them and hears 25.
- **Keys** live only in memory and are never logged.
- **One call's mistake is its own.** A panic in the bridge's own code, on any of its goroutines, ends that call and is logged; the others go on. A panic on a goroutine that LiveKit's SDK or its WebRTC library started for itself cannot be caught, and ends the bridge.
- **A bot that breaks its call on purpose** makes the server set it up anew, six times in about 40 seconds and then no more, or once a minute if it lets the call hold that long. There is no limit of its own for that, because it buys nothing: a bot has one call at a time, and may ask for a new one with opcode 4 far more often, held only by the write limit of its account and 120 gateway frames a minute.
- **No foreign names.** The bridge looks up one name only, the one the operator set.

What is left:

- Somebody who can send with a bot's own source address, and knows its random SSRC, can use up its allowance of 110 packets a second and so disturb its sound. They cannot be heard.
- A few packets of a bot can carry nonces that the bridge used before, see below.
- With the old encryption the header of a packet is not protected, see above.
- A right that goes is enforced in two places, LiveKit and the bridge, each told separately. The bridge drops sound in both directions from the moment it is told, whatever LiveKit is doing then. LiveKit enforces Speak, a server mute and the eviction from a call by itself as well. That a bot deafened itself is known to the bridge alone.
- Both are told by the server. When its connection to the bridge falls silent, the bridge ends the call after 15 seconds; until then the last rights it heard of count.

### Two counters under one key

- Most libraries count from a small number, songbird (serenity, poise) from a random one, and some write it in the other byte order. The bridge knows neither before it has two packets from the bot.
- Until then it uses numbers that no counter from a small one reaches in more than a year, in either byte order. After that it begins 2^31 away from where the bot began.
- A bot whose counter comes to lie on those early numbers, or within a million below them, costs the call its key: the call ends, and the server sets it up anew with another, as after any break. For a random start that happens in about one call of a thousand, after an hour of listening to ten people before the bot's first own packet; less listening makes it rarer.
- What is left is the packet that shows the clash, and those that the bot sends before it hears that its call ended. Somebody who recorded the whole call can have packets of both sides under the same nonces, and learn from each pair what the two have in common. In a simulation one call shared up to 6 nonces when the bot sent 5 more packets, and up to 16 when it sent 15 more, which is 0.3 seconds of sound. The bridge uses the sound of none of them, and seals nothing with that key any more.
- The key is also given up after a billion packets in one direction, or when a bot's counter leaps by more than a million.

## What was measured

On the development computer on 2026-12-22, with other work keeping its load around 25, in containers without a way out: a debug build of the server, LiveKit 1.13.11, the bridge limited to one processor, and a second participant that recorded what LiveKit gave it.
The bots are unedited libraries that dialled Discord's own host names, which the rig answered.
The sound is a made-up 20-second tone of 1 kHz at -20.07 dB.

| | discord.js 14.28.1, voice 0.19.2 | discord.py 2.7.1 | Lavalink 4.3.0, Shoukaku 4.3.0 |
| --- | --- | --- | --- |
| Join | 66-91 ms | 55-85 ms | 86 ms |
| Opus file, packets lost | 0 of 1001 | 0 of 1001 | 0 of 1001 |
| Level heard | -20.07 dB | -20.07 dB | -20.07 dB |
| Delay from the bot's packet to the listener, median and 99th percentile | 0.52, 1.79 ms | 0.32, 1.24 ms | 0.71, 2.93 ms |
| WAV encoded by the bot | 0 lost, -20.18 dB | 0 lost, at the half volume it was set to | 0 lost, -20.15 dB |
| Silence when it goes to another call | 0.08-0.12 s | 0.27-0.28 s | 0.21 s |
| Silent after a server mute, losing Speak, losing Connect | before the next packet | before the next packet | before the next packet |
| Sound again after unmute, Speak given back | 0.51, 0.40 s | 0.54, 0.52 s | 0.50, 0.40 s |
| Voice socket cut during play | resumed, a pause of 0.36 s, nothing lost | joined again, 0.11 s of silence | resumed, no pause, nothing lost |
| Another UDP port during play | nothing lost | nothing lost | nothing lost |
| Bridge killed during play | plays on | plays on | plays on |
| Hears a person | 19.98 of 20 s, -20.1 dB | 19.96 of 20 s, -20.1 dB, with discord-ext-voice-recv 0.5.2a179 | cannot listen |

- The delay leaves out the network between the bot and the server, and the buffer a listener's app has.
- How long a bot is silent after the bridge died follows the pauses above and the time the bridge takes to come back: 2 to 8 seconds here.
- Two bots at once in one call played without loss.
- A bot that a moderator removed was silent after 11 ms.
- 500,000 packets in 10 seconds from a stranger, some naming the SSRC of the playing bot, were answered with nothing. That bot lost no packet, and the bridge used 16 % of one processor. One playing bot takes about 1 %, and the bridge about 12 MB.

### Songbird

A small bot on serenity 0.12.5 and songbird 0.6.1, the library with the random counter, built for this test.

- Joined in 0.51 seconds, played an Ogg file and a WAV file at -20.1 dB with no packet lost, and heard a person at -20.1 dB.
- After a server mute, losing Speak and losing Connect it was silent as fast as the bots above, and sounded again a third of a second after it got the right back.
- None of its calls met a clash of the counters. That case is covered by the bridge's own tests only.

### Music bots as people run them

Unedited, each given made-up tones of 60 seconds from a local web server, because the rig has no internet.
The tones have a mean of -26.1 dB; "heard" is what a second participant recorded from LiveKit.
No packet was lost behind the bot in any run, and every gap over 0.1 seconds was already there when the packets left the bot.

| Bot | Library | Passed | Heard |
| --- | --- | --- | --- |
| JMusicBot 0.4.3 | JDA 4.4.1, old encryption | play, pause, resume, volume, queue, skip, stop and leave | -26.4 dB, at volume 25 -40.4 dB |
| evobot | @discordjs/voice 0.17.0, old encryption | play, pause, resume, volume, queue, skip, stop; leaves by itself later | -26.0 dB, at volume 25 -46.0 dB |
| jsb-music | discord.py 2.8.0a | play, pause, resume, volume, queue, skip, disconnect | -38.4 dB at its own default of 25 %, at 100 -26.4 dB |
| lavamusic | Lavalink 4.3.0 | play, pause, resume, volume, queue, skip, leave | -34.0 dB at its own default, at 100 -26.3 dB, at 25 -40.4 dB |
| muse | @discordjs/voice 0.19.2 | play from an HLS stream, pause, resume, volume, queue, skip, disconnect | -26.1 dB, at volume 25 -38.2 dB |

- Lavalink goes on sending for 0.4 seconds after lavamusic left. The bridge drops that, since the bot is out of the call.
- lavamusic also asks for `PUT /channels/{id}/voice-status`, which is not there (see operations.md), and goes on without it.

### The slim-m app as the listener

The web build in a headless Chrome, with the sound measured behind the app's own mixing, and a discord.js bot.

- The bot is in the call 0.3 seconds after it was told to join, with its name, a Bot tag and "Can hear this call", or "deafened" when it deafened itself.
- A tone of -20.1 dB came out at -20.1 dB. At half volume on the bot's slider it was -38.1 dB, at zero nothing.
- The ring was lit in 28 of 28 looks while the bot played, and in none before or after.
- Seventeen seconds after the bot stopped, the app still called its connection fine.

### The compose profile as a whole

`COMPOSE_PROFILES=voice-bridge` with the voice override, all ports on 127.0.0.1: every service became healthy.
A bot reached the stack through Caddy with TLS and played to the web app, at -20.1 dB with no gap over 0.07 seconds.
The names were made up, and LiveKit was given the address of its own container.

### Not tried

JDA 5 and newer, a bot across a real router or the internet, more than two bots at once, and a call with hundreds of real people; that one was only tried against a stand-in for LiveKit.

## What a self-hoster opens

One port more than for calls: 50101/udp to the host, and nothing else.
The setup is in [deploy/README.md](../../deploy/README.md), Discord voice bots.
