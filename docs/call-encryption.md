# End-to-end encrypted calls: the specification

Date: 2026-12-27.
Status: a specification for review ([decision 0170](decisions/0170-end-to-end-encrypted-calls.md)); nothing here is built, and an independent review comes before any code that people would use.
It covers voice, video and screen shares.
Messages stay as they are; what was learned about them is in [research/e2ee-messages-keys-2026-12.md](research/e2ee-messages-keys-2026-12.md).
The media side (what LiveKit's frame encryption does in the builds we ship) is measured separately on the branch `spike/encrypted-calls`; its notes were not there yet when this was written, and section 12 lists what this page needs from it.

## 1. In short

1. Every app makes a new key pair when it joins an encrypted call and forgets it when it leaves.
2. Every sender makes a random secret for their own sound and picture and sends it, sealed, to each person in the call.
3. The server passes the sealed secrets on and cannot open them.
4. Nobody sets anything up, and there is nothing to recover, because nothing outlives the call.
5. Calls between two people and group calls are always encrypted.
6. A voice channel is either encrypted or normal, which whoever manages the channel chooses; a normal channel keeps captions and transcripts from the server, an encrypted one has none.
7. A call is one or the other from its first to its last moment.
8. Bots can play into an encrypted call and are never sent a key, so they hear nothing.
9. An app that cannot decrypt is told so before it joins; it never hears noise, and nobody's call becomes readable because of it.
10. A dishonest server can still pretend to be somebody by swapping keys; only comparing the call code shows it, as with Discord.

## 2. What others protect, and where slim-m stands after this

| | Calls | Messages |
| --- | --- | --- |
| Discord | End to end for direct, group and voice channel calls and Go Live, always on; stage channels are not ([Discord, 2026-05-18](https://discord.com/blog/every-voice-and-video-call-on-discord-is-now-end-to-end-encrypted)) | Encrypted on the way only; "no current plans" for more (same page) |
| Slack | Encrypted on the way; no end-to-end encryption is claimed for huddles ([Slack help](https://slack.com/help/articles/115003560786), read 2026-12-27) | On the way and on disk; own keys for large customers |
| Teams | Normally on the way only; end to end can be switched on for one-to-one calls, and for meetings with Teams Premium ([Microsoft, updated 2026-10-06](https://learn.microsoft.com/en-us/microsoftteams/teams-end-to-end-encryption)) | On the way and on disk, never end to end |
| slim-m today | On the way only: the Space's server and its media server can hear a call | On the way only |
| slim-m after this | End to end for direct and group calls, always; for voice channels by choice | Unchanged |

After this slim-m is at Discord's level for direct and group calls, and for every voice channel that is set to encrypted.
It is ahead of what Slack states and of Teams' defaults.
For messages all four are at the same level.
One difference remains: on slim-m the server's operator is somebody the members know, which makes the operator both easier to trust and more curious.

A Slack marketing page speaks of end-to-end encryption for huddles, but the help article does not; this page follows the help article.

## 3. What each party can and cannot learn

| Who | Can learn | Cannot learn |
| --- | --- | --- |
| A thief with a locked or switched-off device | Nothing about past calls; no call key was ever written to disk | What was said |
| Somebody on the network, Cloudflare included | That data flows, how much and when | What is said, who speaks to whom inside the server |
| The server's operator, watching | Who is in which call, when, from which address, who speaks when, and how much data each picture takes | What is said or shown in an encrypted call |
| The server's operator, cheating | As above, and everything if they swap keys and nobody compares the code | Nothing is hidden from a swap that nobody notices |
| The owner of a rented machine | What the operator can, because they can read its memory | The same as for the operator |
| Another member in the call | Everything said, and they can record it | What was said before they joined or after they left |
| Another member outside the call | Who is in it, where the Space shows that | What is said |
| A bot in the call | Who is in it | What is said |

In a normal channel the operator and the rented machine's owner can also hear the call, as today.

## 4. What is taken from others

### Discord's DAVE

Read: [the protocol, 1.1.4](https://github.com/discord/dave-protocol) (commit 1b2b706ad, 2025-08-14), libdave 1.3.0 (2026-11-10), and [Trail of Bits' reviews](https://github.com/trailofbits/publications) of the design (2024-08) and the code (2024-09).

| Taken | How it looks here |
| --- | --- |
| Keys for one call, no setup, nothing to recover | The same |
| One key per sender | The same |
| New keys when somebody joins or leaves; old ones kept 10 seconds for late frames | The same |
| Persistent device keys only for those who ask | The same, off at first |
| A code that everybody in the call can compare | The same idea, as 8 words instead of 30 digits |
| The server vouches for who owns a key | The same, and here the vouch is signed, so a lie leaves proof |
| Findings of the reviews | Removed people stay shown until keys have changed; the reason for a failure is told apart on screen; AV1 stays refused; new random secrets instead of a long ratchet |

Not taken: MLS, the group key agreement of [RFC 9420](https://www.rfc-editor.org/rfc/rfc9420).
MLS is right for very large groups, where a pairwise message to each member costs too much.
It needs one shared state that all members agree on in order, and Discord added a whole recovery path for when they do not.
With at most 50 people the pairwise way costs about 7 KB of sealed data up and down per device for each change (49 messages of 142 bytes, before the wrapping of the live connection), and a failure touches one pair of people instead of the call.
[Element Call](https://github.com/element-hq/element-call) does the same on LiveKit.
MLS should be looked at again if calls grow past 50 people.

### LiveKit's frame encryption

[LiveKit's documentation](https://docs.livekit.io/transport/encryption/) says that keys are the application's job, and that signalling and server API calls are not covered.
Taken as it is: AES-128-GCM for each encoded frame, a ring of 16 key slots per person, the slot's number in the frame's trailer.
Nothing about the frame format is ours.

## 5. The exact bytes

All numbers are big-endian.
Ids are the 16 bytes of the UUID.
A label is ASCII text and one zero byte; no label is the beginning of another.
The programs in [scripts/call-keys](../scripts/call-keys) make and check everything in this section.
On 2026-12-27 both agreed on Linux with every vector, and both refused the same 28 bad cards and key messages for the same reasons.
The Rust one uses RustCrypto and the Dart one libsodium, so two separate implementations agree; other platforms have not been run.

### 5.1 The call card

One per app per call: 101 bytes.

| Offset | Size | Field |
| --- | --- | --- |
| 0 | 1 | version, 1 |
| 1 | 1 | kind, 1 for a card |
| 2 | 16 | the channel's id |
| 18 | 16 | the member's id, for a person or a bot; for spoken text the id of the member it speaks for |
| 34 | 1 | role: 1 person, 2 bot, 3 spoken text |
| 35 | 1 | app: 1 installed app, 2 browser, 3 program on or beside a server |
| 36 | 1 | abilities: 0 today; a bit that is not known is ignored |
| 37 | 32 | the X25519 public key made for this call |
| 69 | 32 | the device's Ed25519 public key, or 32 zeros |

`card_id = SHA-256("slim-m call card id v1\0" || card)`.

Two signatures of 64 bytes travel beside the card, both Ed25519 ([RFC 8032](https://www.rfc-editor.org/rfc/rfc8032)):

- The vouch, by the server's identity key (decision 0112), over `"slim-m call card vouch v1\0" || card`.
- The device signature, over `"slim-m call card device v1\0" || card`, or 64 zeros when the card has no device key.

The identity key already signs three formats for connections, each with its own context text.
The vouch is a fourth, and no text of one is a valid text of another.

An app accepts a card only if all of this holds, checked in this order:

1. The length is 101, the version 1, the kind 1.
2. The role is known and fits the app: a person has 1 or 2, everything else 3.
3. The channel is the one it is in.
4. The X25519 key is not one of the few that give everybody the same secret.
5. The vouch is valid for the identity key the app has pinned.
6. The device signature is valid, or both the device key and the signature are zeros.

### 5.2 The key message

The plain text is 102 bytes.

| Offset | Size | Field |
| --- | --- | --- |
| 0 | 1 | version, 1 |
| 1 | 1 | kind, 2 for a sender's secret |
| 2 | 32 | card id of the sender |
| 34 | 32 | card id of the receiver |
| 66 | 4 | key number, from 1, one higher for each new secret |
| 70 | 32 | the sender's secret, random |

It is sealed with `crypto_box` ([NaCl](https://nacl.cr.yp.to/box.html): X25519, XSalsa20, Poly1305) from the sender's call key to the receiver's, with a random nonce of 24 bytes.
On the wire: `nonce || box`, 142 bytes.

The receiver opens it with the key on the sender's card, then checks version, kind, both card ids and the number.
A lower number than the last one is dropped.
The same number with the same secret is a repeat and does nothing; with another secret it is refused.
The two card ids matter: the shared secret of a pair is the same in both directions, so without them a server could send somebody's own message back to them.

### 5.3 From the secret to the keys

HKDF-Expand with SHA-256 ([RFC 5869](https://www.rfc-editor.org/rfc/rfc5869)), 32 bytes each; the secret is random, so the extract step is not needed.

- `media_key = Expand(secret, "slim-m call media v1")`, given to LiveKit for that person in slot `key number mod 16`.
- `caption_key = Expand(secret, "slim-m call caption v1")`, set aside for section 9 and used by nothing.

LiveKit derives its AES key from `media_key` once more.
That step must be its HKDF, not its default of 100,000 rounds of PBKDF2: the input is already random, and with 50 people each change would cost 49 slow derivations.

### 5.4 The call code

Optional, and the same for everybody in the call.

1. Sort the card ids of the people in the call. Bots and spoken text are left out, because they hold nobody's key.
2. `digest = SHA-256("slim-m call code v1\0" || count as 2 bytes || ids)`.
3. `salt` = the first 16 bytes of `SHA-256("slim-m call code salt v1\0")`.
4. Argon2id, version 1.3, with 64 MiB, 2 passes, 1 lane, gives 16 bytes.
5. The first 88 bits, 11 at a time, pick 8 words of the list that decision 0112 uses.

The code changes whenever somebody joins, leaves or gets a new card.

How strong it is: a server between two people chooses a false card for each of them, so it can look for any two sets that give the same words.
That takes about 2^44 slow tries on each side, not 2^88.
It can only start when both real cards are there, so it would have to finish during the call, at 64 MiB of memory for every try.

### 5.5 Limits and versions

- At most 50 people and 14 bots or spoken texts, so 64 cards.
- One person has one card in a call; a newer one replaces it.
- A key message for somebody not in the call is dropped by the server.
- An app drops a kind of message it does not know and carries on.
- A change to any byte above is version 2. An app says which versions it can do when it asks to join, and a call uses one version from start to end.

## 6. How a call goes

**Joining.**
The app asks to join and says that it can do version 1.
The server answers with a media token and with whether the call is encrypted.
The app makes a key pair, sends its card and gets it back vouched, together with everybody else's.
The server vouches only for the member who is signed in, and only for the channel they were let into.
Everybody in the call makes a new secret and sends it to all, the newcomer included, and the newcomer sends theirs.
The newcomer is never given an older secret, except one that is less than 10 seconds old (see below).

**Who gets a secret.**
Only a card with role 1 that passed every check in 5.1 and whose owner is shown in the call's list.
In direct and group calls it must also be a member of that conversation as the app itself knows it.
A bot's card, or a participant of the media server without a card, is never sent one.

**New secrets.**
A sender makes a new secret in three cases: after somebody leaves or is removed (changes within one second are taken together), after somebody joins (at most once in 10 seconds; in between, a newcomer gets the newest one), and every 10 minutes.
It is used one second after it was sent, and receivers keep the one before for 10 seconds.
A newcomer can therefore at worst decrypt the 10 seconds before they came, and only with a recording of the encrypted data.

**Leaving.**
The app forgets its key pair and every secret.
For others the person stays in the list as "leaving" until their own sender uses a new secret, about one second.

**Reconnecting.**
A short break changes nothing: the card and the secrets stay.
If a secret is missing, the app asks for it once a second, up to five times; then it joins again by itself with a new card.
After a restart the app has a new card, like anybody who joins; key numbers count from 1 again, because they belong to a card.
When the server restarts, the apps send their cards again and the call goes on.

**Several devices.**
A member is in one call on one device, as now; joining on a second device moves the call there, and the first card is gone.

**Moved by a moderator.**
Being moved to another channel is leaving one call and joining another.
If the first was encrypted and the second is not, the app says so before it sends any sound: "This call isn't end-to-end encrypted", with Join and Leave.

**What is encrypted.**
Microphone, camera, screen share, the sound of a share, and every backup stream of these.
Not covered, and said so in the details: the call's chat, reactions, the canvas, games, soundboard clips (each app plays the Space's own file), who speaks when, and who is there.

## 7. A choice for each channel

This is Teams' way with the owner's decision of 2026-12-27: normal calls keep captions and transcripts from the server, encrypted calls have none, and captions made on each speaker's device may come later.
There is no helper on the server that people let into an encrypted call.

### 7.1 What is the default

| Kind of call | Encrypted | Can it be changed |
| --- | --- | --- |
| Direct call | Always | No; server captions and transcripts do not exist there today either |
| Group call | Always | No, for the same reason |
| Voice channel and canvas call, first release | No, as today | Yes, per channel |
| New voice channel, once the browser can join | Yes, unless the Space writes transcripts for every call | Yes, per channel |
| Existing channel at that moment | As it is; the administrator is shown the list once and can switch all without captions or transcripts together | Yes, per channel |
| Temporary room | As the channel it was made from | By its owner only through that channel |

The setting is written down for each channel and never follows another setting silently.
Switching transcripts on for a Space therefore does not end encryption anywhere; the settings page says how many channels stay without them.

### 7.2 Who sets it, and where

Whoever may manage the channel (MANAGE_CHANNELS), in the channel's settings under Call, and in Create channel.
The change is kept in the audit log.

- Label: "End-to-end encrypted calls".
- Description: "Only people in the call can hear; captions and transcripts stop."

There is no switch for the whole Space that forbids encrypted calls; section 14 asks the owner.

### 7.3 What members see

| Moment | Encrypted | Normal |
| --- | --- | --- |
| Channel list | Nothing | Nothing |
| Before joining | A lock and "End-to-end encrypted. No captions or transcripts." | As today, with the notice about transcripts where the Space writes them |
| Before joining a channel that was encrypted last time | - | "Calls here are no longer end-to-end encrypted.", once, with Join and Cancel |
| In the call | A lock beside the call's name | No lock |
| Tapping the lock or the call's name | "Only people in this call can hear and see it.", then "Compare call code" and what is not covered | "The Space's server can hear this call." |
| Captions button | Shown but off: "Not available in encrypted calls" | As today |
| A bot plays without encryption | On the bot's tile: "Not encrypted" | Nothing |
| A person's key has not arrived | On the tile: "Connecting securely", then, if it fails, "Can't decrypt" with Try again | - |

The lock is drawn by the app from its own state: this app encrypts what it sends, and refuses a person's stream that is not encrypted.
It is never drawn because the server says so.
On a narrow window the details open as a sheet, on a wide one beside the call, following [the surface rules](design/desktop-vs-mobile.md).

### 7.4 What bots do

| | Encrypted call | Normal call |
| --- | --- | --- |
| Music and video bots | Play. They have a card with role 2, send their secret to everybody and are sent none | Play |
| A bot that cannot encrypt yet | Plays, marked "Not encrypted"; what people say stays sealed | Plays |
| Bots and modules that listen | Do not hear; asking for call audio is refused with the reason | As today, with consent |
| Spoken text (`/tts`) | Speaks, with a card of role 3. The server knows the text, because it is a message | Speaks |
| Voice commands ("hey space") | Off, because the server would have to hear | As today |
| Bots over the Discord-compatible API | The bridge has the card. Sound between the bot and the bridge is readable to the server that runs the bridge; the bot hears nothing | As today |

Discord itself asks more of bots: since March 2026 a bot without DAVE cannot join (reported by Help Net Security).
Ours may stay for a while, because only its own sound is open.

### 7.5 Changing it while a call runs

The change is stored at once and is true for the next call, which begins when the running one is empty.
The person who changes it sees "Starts with the next call" beside the switch.
The running call keeps what it has, whatever anybody sets.
So nobody who joined an encrypted call can end up in a normal one, and nobody loses captions in the middle of a sentence.
This also means that the server can never ask an app to stop encrypting; there is no such message.

## 8. Older apps, the browser and mixed calls

Two rules hold everywhere: a person's sound is never sent open in a call that shows a lock, and nobody is left with silence or noise.

| Case | What happens |
| --- | --- |
| An older app joins an encrypted channel | The server gives it no media token. An app that knows the answer shows "Update the app to join"; an even older one shows the server's sentence |
| The browser, before it can decrypt | The same, with "Open the app to join" |
| A direct call to somebody who has only an older app or the browser open | It rings. When they answer, the caller is asked once: "Their app can't encrypt this call." with "Call without" and "Hang up". The other side sees that it is not encrypted |
| A direct call where one device of the other person can decrypt | It rings everywhere, and answering there is encrypted |
| A group call with an older app | The call stays encrypted, and that person is told to update |
| The caller's app remembers that calls with this person were encrypted | It adds "Your last call with them was encrypted." to the question |
| The transition is over (all supported apps can decrypt) | "Call without" goes away in the app itself, not by a setting on the server |

A server could claim that the other person's app is old in order to get an open call.
It cannot do so unseen, because the question appears and the lock does not.

The browser can decrypt with LiveKit's worker script, and is built second.
Its promise is weaker, because the server delivers the page itself and could deliver another one; the details say "In the browser, you also trust this Space's server."

## 9. Room for captions made on each speaker's device

Not built now.
What is fixed today so that it needs no new version later:

- `caption_key` comes from the secret that people already get, so no new keys have to be sent, and everybody who may hear a speaker, and nobody else, can read their captions.
- Kind 3 is set aside for a caption: `version || 3 || sender's card id || key number`, then a nonce of 24 bytes and the text sealed with XChaCha20-Poly1305 under `caption_key`, with the first four fields as authenticated data.
- Bit 0 of the card's abilities is set aside for "this app sends captions of its own speech", so that others can be told whose captions are missing.
- Apps ignore abilities and kinds they do not know, so calls with a mix of apps work.
- The server passes a caption on like a key message and cannot read it.

A transcript that is kept afterwards is a separate question.
Without lasting personal keys the server could keep only something nobody can open later, so a transcript would live on the devices that were in the call.

Until then a person can use the captions of their own system, which are made on the device and work with any call: [Windows 11](https://support.microsoft.com/en-us/accessibility/windows/use-live-captions-to-better-understand-audio) (updated 2026-11-26), [Android](https://support.google.com/accessibility/android/answer/9350862) and [Apple](https://support.apple.com/guide/iphone/get-live-captions-of-spoken-audio-iphe0990f7bb/ios) (both read 2026-12-27).

## 10. Captions and transcripts elsewhere

**Teams, normal calls and meetings.**

- Speech is turned into text by Microsoft's speech service, in the region of the organisation; caption data is deleted after the meeting ([Microsoft support, updated 2026-10-14](https://support.microsoft.com/en-us/office/use-live-captions-in-microsoft-teams-meetings-4be2d304-f675-4b57-8347-cbd000a21260)).
- Captions are off until a person turns them on, and an administrator can forbid them; transcription is allowed by default in new policies ([Microsoft, updated 2026-11-07](https://learn.microsoft.com/en-us/microsoftteams/meeting-transcription-captions)).
- Transcripts are kept in OneDrive or SharePoint ([Microsoft, 2026-09-23](https://learn.microsoft.com/en-us/microsoftteams/tmr-meeting-recording-change)). People of the same organisation can read them afterwards and the organiser can download and delete them ([Microsoft support, updated 2026-10-14](https://support.microsoft.com/en-us/office/view-live-transcription-in-microsoft-teams-meetings-dc1a8f23-2e20-4684-885e-2152e06a4a8b)).
- Everybody sees a notice when transcription starts (same page). Spoken announcements and asking each person first are policies an administrator can use ([Microsoft, 2026-12-23](https://learn.microsoft.com/en-us/microsoftteams/recording-transcription-overview)).

**Teams, end to end.**
Live captions, transcription, recording and real-time text are gone in encrypted calls and meetings, "because the service can't decrypt media" ([Microsoft, updated 2026-10-06](https://learn.microsoft.com/en-us/microsoftteams/teams-end-to-end-encryption)).
No announcement of captions made on the device for these calls was found on 2026-12-27.

**The others.**

| Product | With end-to-end encryption |
| --- | --- |
| Zoom | No live transcription, no cloud recording, no AI features ([Zoom, updated 2026-12-07](https://www.zoom.com/en/blog/post-quantum-encryption-zoom-meetings/)) |
| Google Meet, client-side encryption | No captions, transcriptions or recordings ([Google, read 2026-12-27](https://support.google.com/meet/answer/11605714)) |
| Webex | No automated captions or transcription ([Cisco, read 2026-12-27](https://help.webex.com/en-us/article/5h5d8ab)) |
| Discord | No captions of its own were found in any call; members ask for them ([forum](https://support.discord.com/hc/en-us/community/posts/360063450132), seen in search results only) |
| FaceTime | Keeps captions: calls are end to end ([Apple](https://support.apple.com/guide/security/facetime-security-seca331c55cd/web)) and the Mac makes the captions itself ([Apple](https://support.apple.com/guide/facetime/fctmcd23d9be/mac), seen in search results); both 2026-12-27 |

**Our three options.**

| Option | Keeps captions | What people must understand |
| --- | --- | --- |
| A choice per channel (chosen, now) | In normal channels, exactly as today | One switch with one consequence |
| Each speaker's own device (chosen, later) | In encrypted calls too, where the device is strong enough | Whose captions are missing |
| A helper that people let in (not chosen) | Yes | That a call with a lock has a listener on the server |

An automatic choice ("encrypted unless somebody wants captions") was considered and left out: the lock would come and go, and people would stop reading it.
Teams, Zoom, Meet and Webex all make the same trade as our first step.

## 11. Libraries

Looked up on 2026-12-27.

| Part | Library | Why |
| --- | --- | --- |
| App, all six platforms | libsodium 1.0.22 through the Dart package `sodium` 4.1.2+1 | [Reviewed in 2017](https://www.privateinternetaccess.com/blog/libsodium-audit-results/) (1.0.12 and 1.0.13, no serious findings), constant time, builds itself for every platform. 4.1.2+1 is the newest that works with our Dart 3.13. The Dart wrapper itself has no review that we found |
| Server | `ed25519-dalek` 2.2.0, already used | Only signs the vouch; the server never handles a call secret |
| Spoken text and the bot bridge | `crypto_box` 0.9.1, `hkdf` 0.12, already in our lock file | They send as participants |
| Frames | LiveKit's own | Nothing of ours |

- `crypto_box` in Rust accepts the few bad X25519 keys that libsodium refuses, which was a hole elsewhere ([CVE-2025-62514](https://nvd.nist.gov/vuln/detail/CVE-2025-62514)). Our check 4 is therefore written out, and the vectors test it on both sides.
- [RUSTSEC-2026-0620](https://rustsec.org/advisories/RUSTSEC-2026-0620.html) (`curve25519-dalek`, wrong results with AVX-512) names 1.1.0 to 5.0.0. Our 4.1.3 is affected only when built with a nightly compiler, which we do not use. Verify with `verify_strict` always.
- libsodium's CVE-2025-69277 is fixed since 1.0.21.
- `pinenacl` and `cryptography`, already in the app, are not used here: the second one's Ed25519 in Dart takes a different path for different secret bits.

**What the app's WebRTC build needs.**
These changes in [webrtc-sdk, branch m150_release](https://github.com/webrtc-sdk/webrtc/commits/m150_release) must be in every platform's build before a lock is shown:

| Change | Date | Without it |
| --- | --- | --- |
| #297, checks frames that the server marks as its own | 2026-10-06 | A server may be able to play its own sound to people in an encrypted call |
| #311, keys no longer written to the log | 2026-10-13 | A debug log that somebody sends us could hold keys |
| #324, drops frames that are too short | 2026-11-02 | A broken frame is handled badly |
| #327, H.264 key frames | 2026-11-03 | H.264 pictures may fail |

In the LiveKit SDK, two points were open on that day: [#1353](https://github.com/livekit/client-sdk-flutter/issues/1353) (a sender does not move to a new key slot) and [#1366](https://github.com/livekit/client-sdk-flutter/issues/1366) (early state changes are missed).
The first one concerns exactly what section 6 does, so it must be tested.

## 12. What the media trial has to answer

1. Does every frame of a person leave encrypted, also the VP8 backup of an H.264 share, the sound of a share and a track published in the middle of a call?
2. Can the server's answer switch encryption off, as [the research of 2026-12-24](research/e2ee-calls-2026-12.md) read in the source? The app must decide by itself and stop the track instead.
3. Is AV1 always refused? LiveKit sends it open.
4. Does a new key slot take effect on every platform without a gap in the sound?
5. Can the HKDF choice be made on all platforms, with the same result on each?
6. What do 50 people cost on an older phone?
7. Which release of each platform's WebRTC build holds the four changes above?

If the answer to 1, 2 or 3 is no on a platform, that platform does not get encrypted calls until it is fixed.

## 13. Attacks and mishaps

"Nothing" means that nothing stops it, and that we say so.

| # | What happens | What stops it, or the honest sentence |
| --- | --- | --- |
| 1 | The media server records everything | It has only sealed frames |
| 2 | Somebody on the network or Cloudflare listens | Sealed frames inside TLS and DTLS |
| 3 | Somebody between app and server swaps keys | The vouch needs the server's own key, which the app has pinned |
| 4 | The server swaps keys and sits in the middle | Nothing by itself. The call code shows it, if people compare |
| 5 | The server adds a hidden listener to the media room | It gets sealed frames and no key; an app gives keys only to cards of people it shows |
| 6 | The server adds a made-up member | They appear in the list of everybody. In direct and group calls the app refuses anybody who is not in the conversation |
| 7 | The server adds a second device of a real member | It replaces that member's card, who loses the call and joins again; the code changes. Otherwise as 4 |
| 8 | The server says that the call is normal | No lock, and the app asks before joining a place that was encrypted before |
| 9 | The server says that the other person's app is old | The caller is asked, and sees no lock. During the transition nothing more |
| 10 | The server's media answer switches encryption off | The app must ignore it and stop the track; depends on section 12 |
| 11 | The server plays sound of its own as a person | Frames of people without a valid seal are dropped; depends on change #297 |
| 12 | The server plays sound of its own as a bot | Possible while open bot sound is allowed; it is shown as a bot and "Not encrypted" |
| 13 | The server repeats an old key message | Older numbers are dropped, and a new call has new keys |
| 14 | The server sends somebody's message back to them | The card ids inside do not fit |
| 15 | A key message is passed off as another sender's | It does not open with that sender's key |
| 16 | A bad public key that gives a known secret | Refused by check 4 |
| 17 | A signature that is changed but still valid | Strict checking refuses it, and nothing depends on a signature being unique |
| 18 | A vouch is used for another purpose | Every signature has its own label |
| 19 | A member records the call | Nothing can stop that |
| 20 | A member passes the keys on | Nothing. They could pass the sound on as well |
| 21 | A member and the media server together speak as another member | Possible, because a receiver of a secret can also seal with it. Discord's protocol has the same limit |
| 22 | The media server repeats a frame of the last minutes | LiveKit does not check for it; a new secret every 10 minutes sets the limit |
| 23 | A member sends different pictures to different people | Possible, and found in Discord's review as well; it harms no secret |
| 24 | A removed member goes on listening | For about a second, until the new secret is used, and only if the server helps |
| 25 | A newcomer decrypts what was said before | At most 10 seconds, with a recording of the sealed data |
| 26 | A phone is stolen later | Call keys are gone; they were never on disk |
| 27 | A device has spyware | Nothing. It hears what the person hears |
| 28 | Keys end up in a log, crash report or debug log | Change #311, no key in our own log lines, and a test that searches the logs |
| 29 | The server delivers a changed web page | Nothing in the browser; the details say so |
| 30 | A changed app is released | Signed releases and public source; nothing stops somebody who holds our release keys |
| 31 | The server drops messages so that a call never works | It can always refuse service. The app says "Can't decrypt" and never falls back to open |
| 32 | The server drops only the news that somebody left | The person stays visible in the list; secrets still change every 10 minutes, but the person still gets them |
| 33 | Somebody floods the call with cards or messages | 64 cards, size limits and the existing rate limits |
| 34 | People join and leave quickly, 50 at a time | Changes are taken together; at most one new secret a second for leaving, one in 10 seconds for joining |
| 35 | Speech is guessed from the size and timing of the data | Nothing special is done. Opus with a varying rate gives something away; Discord has the same limit |
| 36 | An imitated voice reads the code aloud | A code read in the call can be imitated by whoever is in the middle; compare it in person or over another service |
| 37 | The random numbers of a device are bad | The system's generator through libsodium; nothing beyond that |
| 38 | The computer's clock is wrong | No rule depends on the time of day |
| 39 | An administrator switches a busy channel to normal | True only for the next call, and then the app asks once |
| 40 | Somebody thinks the chat in the call is encrypted too | The details name what is not covered |

## 14. Open questions, with a recommendation

| Question | Recommendation |
| --- | --- |
| Do new voice channels start encrypted once the browser can join? | Yes, except in a Space that writes transcripts for every call |
| May an administrator forbid encrypted calls for a whole Space? | No switch at first. The channel setting is enough, and direct calls are never captioned anyway |
| Show the call code in the first release? | Yes, inside the details; it is the only thing that shows a cheating server |
| "Recognise my devices" (a lasting key for each device, so that friends are warned about a new one) | Leave it out at first. The field in the card is there; it needs its own screen and causes questions at every new phone |
| How long may bots play unencrypted? | Until our own bots encrypt, then decide about others |

## 15. Building it

### Server

- Migration 0430: `channels.call_encrypted`, 0 or 1, default 0. Migration 0431: the running call's own value in its `voice_sessions` rows, so that a restart does not change a running call. No table ever holds a card or a key.
- `PUT /channels/{id}/voice/card`: takes card and device signature, gives back the vouch and everybody's cards.
- `POST /channels/{id}/voice/keys`: up to 50 sealed messages, each with the receiver's card id.
- `POST /channels/{id}/voice/keys/wanted`: asks named senders to send again.
- Live events to people in the call only: card, card gone, key, key wanted. They are not kept.
- The join request says which versions the app can do. The answer says whether the call is encrypted, or refuses with a reason of its own.
- Transcription, module call audio and voice commands refuse an encrypted call in one place, beside `is_community_voice`.
- Each route comes with `schema/openapi.yaml` and its client binding.

### Client

- A new package `call_keys`, without Flutter: cards, messages, code. It checks `vectors.json` in its tests.
- In `rtc`, a class with a host of closures: the state of section 6, and the rule that a person's track is sealed or stopped.
- In `api`, the routes. In `app`, the lock, the details, the question before an open call, and the channel setting.

### Tests

- The vectors in Rust and Dart.
- The state of section 6 with a made-up clock and a network that loses, repeats and reorders messages; one run of 50 people.
- One server test for each refusal: a card for another member, another channel, a bot asking for keys, an old app, a listener.
- End to end in two apps: the media server's own recording must not be playable, and no key may appear in any log.
- A test that fails if any track of a person in an encrypted call has no seal.
- Pictures of every state in section 7.3 at every shipped size.

### Order

1. An independent review of this page.
2. The media trial's answers, and WebRTC builds that hold the four changes.
3. `call_keys`, the server's part and the state machine; hidden, no lock.
4. Direct and group calls between installed apps.
5. The channel setting, with captions and bots as in section 7.
6. Our bots, spoken text and the bridge send encrypted.
7. The browser, then the new default for channels.
8. Later: captions on each speaker's device.

### What needs a real phone

- Answering an encrypted call from the lock screen, on iPhone and Android.
- Switching between Wi-Fi and mobile data, and an app in the background for ten minutes.
- Sharing the screen from an iPhone, which runs in a process of its own.
- Heat, battery and picture quality with many people on an older phone.
- Bluetooth and the car, where a gap at a key change would be heard first.
