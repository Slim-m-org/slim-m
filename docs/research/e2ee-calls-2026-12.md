# End-to-end encrypted calls for slim-m, with transcripts kept

Date: 2026-12-24.
Status: research for the backlog, nothing was built or run.
"Read" means opened today; "not measured" means nobody has run it on our app.
It builds on docs/research/encryption-research-2026-12-02.md; the identity keys are in section 2 of e2ee-messages-2026-12.md.

## In short
1. Start with calls in direct messages and group direct messages.
   They are never transcribed today (`is_community_voice` in `http/voice/voice_transcription.rs`), so encrypting them costs little: mainly joining from the web app, at first.
2. Transcripts can stay in encrypted calls, if each person's own device writes down only its own microphone and sends the text, sealed, to the others.
   Speech is then never decrypted on our server, and who said what is known without guessing.
3. Music and video bots can stay too.
   With one key per sender a bot gets a key to speak with and is never sent the keys to listen, so it is deaf by arithmetic, not by promise.
4. A helper on our server that writes the transcript is possible, but the call is then not end to end, and the app must say so.
5. The LiveKit Flutter SDK has encryption for all six of our platforms, but the version we pin leaks in our own setup.
   An H.264 share with a VP8 backup would send the backup in clear, and the media server can switch encryption off by a field in its answer.
   Both must be closed before any lock is shown.
6. Confidential computing on rented machines is not believable enough for the sentence "nobody but the people in the call".

## 1. What the December plan gets right, and what changes
Still right: device identity keys come first, calls before messages, a per-participant key sealed to each device, direct messages first, web last.

What changes:
- The sealed-transport plan's phase 4 gives the room key to the server, so that the listener keeps working.
  That hides a call from Cloudflare and from a separate media server, but not from the server.
  It must never be called end-to-end encryption.
  Its client work is the same, so build it once with the source of the key behind an interface.
- "TTS cannot publish without a key" is too strict: it can publish with a key of its own, and still hear nothing.
- "Call chat over LiveKit's data channel is not covered" is out of date.
  LiveKit now encrypts data messages when `encryption` is set (docs, read), and our client sends none.
  Call chat is ordinary messages, so it stays readable by the server until messages are encrypted.
- The on-device transcript was "a later option"; it is now the recommended one, because small speech models became fast enough (section 4).
- The lost redundant audio (RED) under encryption may not need a patch of our own: SDK 2.15.0 asks for Opus retransmission instead.
  Our own finding was that RED cut dropouts from 11 to 0 at 5% loss, so this must be measured, not assumed.

## 2. LiveKit encryption today
### What it does
- AES-128-GCM over each encoded frame, before it is cut into packets, on top of the usual DTLS-SRTP.
- LiveKit does not carry or store keys; the app must (docs, read).
- The first byte of an audio frame, and a few header bytes of a video frame, stay readable so that the media server can forward them.
- API calls and signalling are not covered: the server still sees who is in the call, when, which tracks exist, and who is speaking and how loudly.
- It adds 30 bytes a frame: 12 for the IV, 16 for the tag, 2 at the end.
  At 50 audio frames a second that is 12 kbit/s for each microphone, on top of our 48 kbit/s.
- It is LiveKit's own format from an early SFrame draft, not RFC 9605, so it does not work together with DAVE.
### Per platform, in what we pin
We pin livekit_client 2.13.1, our flutter-webrtc fork at 9141368, WebRTC-SDK 150.7871.01 for phones and Mac, and our libwebrtc wrapper m150.7871.03-hwh264-7 for desktop.

| Platform | State | What is in the way |
| --- | --- | --- |
| Windows, Linux | Built into our libwebrtc (symbols seen in the Linux file) | The H.264 fix below is in; a Linux fault with data encryption was closed in April 2026 |
| Android, iOS, Mac | Built in | The H.264 fault; an open report of a silent freeze on iOS when sending (flutter-webrtc 1872) |
| Web | Needs `e2ee.worker.dart.js`, which our web build does not contain | Firefox to Chrome fails to decrypt video in an open report (client-sdk-js 2103); our microphone worklet has not been tried with it |

- H.264: receivers drop about half of the keyframes from some encoders, because one encrypted field is read too early (rust-sdks 1573, client-sdk-js 2180).
  LiveKit's WebRTC fixed it for the sending side on 2026-11-03.
  Our desktop library was built on 2026-12-19 from the head of that branch (build log, read), so it has the fix; the phone and Mac builds we pin are from August and do not.
- So an update is needed first: livekit_client 2.16.0 of 2026-12-22 brings WebRTC-SDK 150.7871.10 for Android, dated 2026-12-08, which should hold the fix (not checked).
- Trap in that update: 2.14.0 corrected the inverted `red` option, so our `red: false` in `audio_publish_options.dart` would then turn RED off.
- Server and helpers: LiveKit server needs nothing.
  The Rust SDK 0.9.5 of our listener, the Python SDK 1.3.0 of slimbots and the Go SDK 2.20.1 of the voice bridge all have encryption, the Go one as plain functions per audio frame.
### Five ways it fails open (read in 2.13.1; the first two also in today's main branch)
1. **The backup codec goes out in clear.**
   Our policy sends H.264 with a VP8 backup (`video_codec_policy.dart`).
   The SDK publishes the backup on a second sender when the media server asks for it, and the encryption manager only covers the first.
   Fix: no backup codec in an encrypted call, so VP8 only at first.
2. **The media server decides whether we encrypt.**
   The SDK reads the encryption type from the server's answer and does nothing when it says "none", for sending and for receiving.
   A dishonest server can therefore make a client send in clear, or play sound of its own as a person's voice.
   Fix: in an encrypted call, refuse to send or play any track without a working cryptor.
3. **The cryptor is attached after publishing.**
   The first frames may leave before it is there (from the order in the code, not measured).
   Fix: publish silent, and open the microphone when the cryptor reports that it works.
4. **Defaults.**
   The key provider starts as one key for the whole room, and frames may pass while the cryptor is not ready.
   Fix: `sharedKey: false` and `discardFrameWhenCryptorNotReady: true`; empty frames are then dropped too, so mute needs a test.
5. **A new key is not used by itself.**
   Setting a key under a new number leaves the sender on the old one until `setKeyIndex` is called (the same fault is open as rust-sdks 1676).
   Rotation would then look fine and do nothing.

## 3. How others do it
| Product | Keys | Join and leave | What it gives up |
| --- | --- | --- | --- |
| Discord DAVE | MLS group; a key per sender from it | New epoch at every change; old keys kept up to 10 s | Stage channels and all text are not covered; the unencrypted fallback was removed; since March 2026 bots must speak it too |
| Signal | Each device makes a key and sends it through encrypted messages | New key at every join and leave, used 3 s later | No server features |
| Element Call (runs on LiveKit) | Random 16 byte key per sender, sent device to device | Leave: new key, used after 1 s; join: new key unless the current one is under 10 s old | Nothing listed in what I read |
| Jitsi | Random key per sender over Olm | Join: keys move forward by themselves; leave: new random keys | Described as work in progress |
| Zoom | Made on the participants' devices | A code read aloud by the host | Cloud recording, live transcription, AI, phone dial-in, polls, the web app |
| Teams, Webex | Per call; Webex moves to MLS | A code everybody compares | Teams: recording, captions, transcripts. Webex: AI captions, transcripts in the cloud; local recording stays |

- None of these products keeps a server-made transcript in an end-to-end encrypted call.
- Element Call is our nearest model: same media server, same frame encryption, no MLS.
- SFrame is a standard since August 2024 (RFC 9605, updated by RFC 10079 in November 2026).
  Nobody in a call can prove who made a frame, because everyone holds the same keys; a member could fake another member's voice if the media server helps.
- MLS (RFC 9420) is ready as a building block: OpenMLS 0.10.0 came out on 2026-12-22, and it was audited by SRLabs with 8 findings, one of them high.
  Calls do not need it at our size: 10 people sealing a key to 9 others is 90 small messages per change, 25 people are 600.
  Discord needs it for large channels; look again when we want encryption above about 25 people.

## 4. Transcripts
### Option A: every device writes down its own microphone (recommended)
- The device turns only its own person's speech into text and seals the lines with a text key made from its call key.
  The server carries bytes that it cannot read.
- Promise: holds in full.
- Consent gets better: nobody's speech is processed by anyone but themselves, and what they share is text they agreed to.
- One stream per device, no guessing who spoke, and no work while the person is silent.

Speed: share of real time that one stream needs, lower is better.

| Device | Moonshine base | Whisper base.en | Whisper small | Source |
| --- | --- | --- | --- | --- |
| iPhone 16 Pro | 0.02 | 0.06 | 0.18 | arXiv 2612.14803, table 14 |
| Camon 40 Pro (mid-range Android) | 0.05 | 0.18 | 0.62 | same |
| Galaxy S10 (2019) | 0.08 | 0.13 (base) | 0.41 | VoicePing, September 2026 |
| Pop 7 (entry level, 2 GB) | 0.61 | 2.25 | 6.39 | arXiv, same |
| Laptop i5-1035G1, 8 GB | 0.05 | 0.59 (base) | 1.93 | VoicePing |

- The engine matters as much as the model: on the S10, Whisper tiny took 3.5 times real time in whisper.cpp and 0.07 in sherpa-onnx.
- Both sources are vendors, and no call was running beside the test.
- Quality, all on one test set in that paper (word errors): Whisper small.en 15.3%, Moonshine base 18.2%, Whisper base.en 20.6%.
  So Moonshine base lands between the model we ran before December and the one we run now.
- Whisper always works through a 30 second window, even for "yes", which is wrong for short sentences; Moonshine and other streaming models do not.
- Size: Moonshine base about 280 to 290 MB, Whisper small about 490 MB, downloaded only when somebody turns it on.
- Licence: Moonshine is MIT except some older non-English models; it covers 10 languages, and 98.3% of our lines were English.
- `sherpa_onnx` on pub.dev (2.0.4, 2026-12-09) has packages for all six platforms.
- Apple's own SpeechAnalyzer beat Whisper small on clean read English (2.1% against 3.7%), but it needs iOS 26 and our app starts at iOS 15.
- Android's SpeechRecognizer is out: its own documentation says it is likely to send audio away and is not meant for continuous use.
- **Battery: I found no figure I trust.**
  It has to be measured in a real call, together with heat and with whether iOS lets it run while the app is in the background.
- Weak or old devices: the person can choose one other person in the call whose device writes for them, since it already hears them.
  Without that, their lines are missing and the transcript says so; it must not look complete.

Who writes it to the channel:
- Live: each device sends its own lines to the devices in the call, and Captions show them as now.
- Kept: the same lines are stored as sealed rows, and the key of that transcript is sealed to everyone who was in the call.
  Retention and delete go on working, because the server only needs the times and the ids.

What stops working in such a call:
- Someone who was not in the call cannot read the transcript, whatever permission they have; the rule in decision 0113 cannot hold here.
- Search on the server and any later analytics; the app can search the transcripts that it can open.
- The guarantee of `always`: the server can ask for a transcript, but it cannot make a device write one.
- Call stats still work if each device counts its own lines.
### Option B: a helper that people let in
- The listener joins as a visible participant, and each person's device decides whether to send it their key.
  A person who says no is not heard, and that is enforced by the key and not by our include list.
- Promise: broken for those who agreed, for as long as it is there.
- It can be believed only with these rules: never hidden, every person agrees for themselves, everyone gets new keys when it leaves, and the lock changes for everybody.
- Honest words: "The Space's server is listening to write the transcript. This call is not end-to-end encrypted while it does."
- It is cheap, because the listener exists.
- On rented machines it opens again the hole the owner worries about: speech of several Spaces in clear on one computer.
### Option C: confidential computing
- What it is: a virtual machine whose memory the host cannot read, with a signed report of what runs in it.
- What exists: Google asks about $2 per virtual processor and $0.27 per GiB a month on top of an ordinary N2D machine.
  OVHcloud's Scale line, from $638 a month, is said by a blog to include AMD SEV-SNP; OVH's own page did not confirm it to me.
  I found nothing at the price of a small VPS, and no word about it from Hetzner.
- Believable? Not for our sentence.
  TEE.fail took signing keys out of AMD and Intel machines with parts under $1,000 and access to the machine, and forged reports that pass the check; AMD and Intel call that out of scope.
  A Trail of Bits audit of WhatsApp's version found 28 faults, 8 of them high, at a company with a large security team.
- The EFF (September 2026) says sending to such a system automatically can mean the app is no longer end-to-end encrypted.
- Verdict: not now; at most a later hardening of option B, never a reason to show the lock.
### Option D: seal the transcript for the people present, but make it on the server
- Protects the stored text from a stolen backup and from another Space.
- The server still hears the call, so the promise does not hold.

## 5. The other features
| Feature | In an encrypted call | Promise |
| --- | --- | --- |
| Music and video bots | Work, with a key of their own for sending; nobody sends them a key for listening. slimbots needs a release | Holds, the bot is deaf |
| Bots that listen | Only as a helper people let in, as in option B | Broken while it is there |
| Discord-compatible bots | The bridge encrypts the bot's sound with its own key, still without re-encoding. A bot that wants to hear is refused. The bot's side ends at our bridge, so its music is readable there | Holds for people's voices |
| `/tts` | The server knows the typed text and makes the sound, so it is a deaf bot with a label. Better later: the writer's own device speaks. The text goes to the chat as today | Holds for voices, not for that text |
| Voice commands | The speaker's device finds the phrase in its own text and calls the ordinary routes as that person. The server sees the command, not the sentence around it | Holds |
| Noise suppression | No change; rnnoise and DeepFilterNet run before the encoder, on the device | Holds |
| Soundboard | No change; every app plays its own copy. The server knows which clip | Holds for voices |
| Recording | We have none. On the server it is impossible; on one's own device it is possible for anybody, and no design prevents it | Say so |
| Modules with `call.audio` | Off; later they could get text that people's devices send them | Off |
| Marks and notes | Work; a note is sealed like a line | Holds |
| Kick, mute by a moderator | Work, because the server controls the room; a removed person must also cause new keys | Holds |

## 6. Recommendation: one way, in small steps
S is one change, M a few that belong together, L a project in several parts.

| Step | What a person sees | Size | Must exist first |
| --- | --- | --- | --- |
| 1. Trial with a fixed test key behind a developer switch: update the SDK and WebRTC, close the five holes, try every platform pair | Nothing | M | Nothing |
| 2. Trial of the on-device transcript in ordinary calls | A test switch "Write my captions on this device" | M | Nothing |
| 3. Identity keys, shared with messages | Devices list, a code to compare, a notice when a key changes | L | The design in e2ee-messages-2026-12.md |
| 4. Encrypted calls in direct and group messages, in the native apps | A lock, "Only the people in this call can hear it", and the code to compare | L | 1, 3 |
| 5. Live captions in encrypted calls, then kept transcripts sealed for those present | Captions as today; "Saved for the 4 people who were here" | M + M | 2, 4; keeping needs the sealing of e2ee-messages-2026-12.md |
| 6. Deaf bots and the bridge, then encrypted voice channels up to about 25 people | A channel setting, "Encrypted calls", with a list of what is off | M + M | 4, 5 |
| 7. The helper of option B, only if people ask | A changed lock and the honest sentence | M | 4 |

Steps 1 and 2 need no decision and do not wait for each other; either may show that the rest is not worth it.
Step 2 is useful even without encryption: it takes the heaviest work off our server, which matters on rented machines.

How step 4 works:
- Each device makes a random 32 byte key for the call and seals it to every other device in the call, signed by its own device key.
  The message names the call, the channel, the sender's device, the key number and the time, so that an old one cannot be used again.
- It travels over the existing WebSocket as a short-lived signal.
- Somebody joins or leaves: every device makes a new key and starts to use it one second after sending it, as Element Call does; changes close together count as one.
- A device sends its key only to devices on the signed list of people who belong to the conversation.
  The LiveKit identity is only the user id, so the message must carry the device id as well.
- A device that did not get a key shows "Waiting for keys from Ana" and stays silent; nothing falls back to clear.
- Whether a conversation is encrypted is remembered by the apps and signed, never taken from the server alone, or the server could switch it off.
- An old app cannot join, and is told to update.

What stops working in step 4: joining from the web app, `/tts`, bots, the Discord bridge and H.264 encoding on the graphics chip.
Loss of H.264 means more processor work for screen sharing, so measure it on a weak Windows machine.

## 7. The promise, in words we can keep
- Full: "Only the people in this call can hear it. Our server cannot."
- Always beside it, one tap away: "The server still knows who is in the call, when, and who is speaking."
- With a sending bot: "Music bot can play here but cannot hear you."
- With a helper: the sentence in option B.
- Not allowed: a lock for server-held keys, for confidential computing, or before people can compare keys.
- In the web app the server delivers the program itself, so it could deliver one that leaks the keys; that is why web comes last and gets weaker words.

## 8. What does not work
- A server-side transcript together with end-to-end encryption; it is one or the other.
- One key per room if bots stay, because then every bot can listen.
- Whisper small on ordinary phones and older laptops while a call and a game run.
- A complete transcript when one device is too weak and no one writes for it.
- Discord's DAVE end to end through our bridge: its frame format is not LiveKit's, and all our apps would have to speak it.

## 9. For slim-m Cloud
- One LiveKit serves all Spaces there (cloud design, section 8), and one listener would hear several.
  Encrypted calls take the first out of the trusted part, the device-made transcript the second.
- Until step 5, a wall around the listener for each Space, or transcripts off in Cloud, is the honest answer.
- Encrypting only direct calls does not solve the owner's worry about Space A and Space B: voice channels are where most talk is, and they come in step 6.

## 10. Risks and what is not known
- Sound quality at 5% loss without RED is not measured.
- The processor cost of encryption with 10 people and the battery cost of the transcript are not measured.
- A phone woken by a ring needs its device key while it is locked; not tried.
- docs/prod-voice-topology.md gives LiveKit 1.10.1 for prod (read there on 2026-11-02) and compose pins 1.13.11; test with the one that runs.

## Questions for the owner, with my recommendation
1. One switch per private conversation for messages and calls together, as in e2ee-messages-2026-12.md? Recommended: yes, off at first because the web app cannot join, and on by default for new ones once it has run well.
2. Transcript of an encrypted call: readable only by those who were there? Recommended: yes; anything else breaks the promise.
3. The helper on our server: build it? Recommended: not until people with weak devices ask.

## Sources opened today
- Code: livekit_client 2.13.1 (`e2ee_manager.dart`, `key_provider.dart`, `participant/local.dart`, `core/room.dart`), dart_webrtc 1.8.1 worker, our fork at 9141368, webrtc-sdk `frame_crypto_transformer.cc` on m150_release with its history, server-sdk-go 2.20.1 `encryption.go`, rust livekit 0.9.5 `e2ee/`.
- LiveKit: docs.livekit.io/transport/encryption/ with `start/` and `agents/`; client-sdk-flutter CHANGELOG; client-sdk-js 1898, 2103, 2180; rust-sdks 1573, 1676; flutter-webrtc 1872.
- Discord: github.com/discord/dave-protocol protocol.md; discord.com/blog/every-voice-and-video-call-on-discord-is-now-end-to-end-encrypted.
- Signal: signal.org/blog/how-to-build-encrypted-group-calls. Element: matrix-js-sdk 41.3.0 `RTCEncryptionManager.ts`. Jitsi: lib-jitsi-meet doc/e2ee.md.
- Zoom KB0065408; Microsoft "Use end-to-end encryption for Teams calls"; help.webex.com 5h5d8ab.
- RFC 9605, RFC 10079 (first page); crates.io for OpenMLS (the audit only as a search summary).
- Speech: arXiv 2612.14803; voiceping.net offline benchmark; github.com/moonshine-ai/moonshine; gigazine 2026-07-14 on SpeechAnalyzer; Android SpeechRecognizer reference; pub.dev sherpa_onnx.
- Machines: tee.fail; Trail of Bits 2026-04-07; EFF September 2026; Google Confidential VM pricing; ovhcloud.com/en/bare-metal/scale; bex.co 2026-07-31.
