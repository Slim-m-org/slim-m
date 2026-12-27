# End-to-end encrypted calls: the specification

Date: 2026-12-27.
Status: a specification, corrected after a first independent review ([decision 0170](decisions/0170-end-to-end-encrypted-calls.md)); nothing here is built.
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
8. Bots can play into an encrypted call, encrypted like everybody else, and are never sent a key, so they hear nothing.
9. An app that cannot decrypt is told so before it joins; it never hears noise, and nobody's call becomes readable because of it.
10. A dishonest server can still pretend to be somebody by swapping keys. Comparing eight words shows it, as with Discord: the words prove that everybody sees the same list of people, and people must look at that list themselves.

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
| Somebody on the network, or Cloudflare listening | How much data flows and when; Cloudflare also what the server can see of the sign-in and the messages | What is said or shown in an encrypted call |
| The server's operator, watching | Who is in which call, when, from which address, who speaks when, and how much data each picture takes | What is said or shown in an encrypted call |
| The server's operator cheating, or Cloudflare changing what it passes on | As above, and everything if they swap keys and nobody compares the words | Nothing is hidden from a swap that nobody notices |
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
| A code that everybody in the call can compare | The same idea, as 8 words instead of 30 digits |
| The server vouches for who owns a key | The same, signed. A swapped card carries the server's signature, but it proves a lie only to somebody who kept it and can show the member's true card; our apps keep neither |
| Findings of the reviews | Removed people stay shown until keys have changed; the reason for a failure is told apart on screen; AV1 stays refused; new random secrets instead of a long ratchet |

Not taken: persistent device keys (section 5.1), and MLS, the group key agreement of [RFC 9420](https://www.rfc-editor.org/rfc/rfc9420).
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
On 2026-12-27 both agreed on Linux with every vector, both refused the same 29 bad cards and key messages for the same reasons, and both failed when a check or a field was taken out of a copy.
The Rust one uses RustCrypto and the Dart one libsodium, so two separate implementations agree; other platforms have not been run.

### 5.1 The call card

One per app per call: 86 bytes.

| Offset | Size | Field |
| --- | --- | --- |
| 0 | 1 | version, 1 |
| 1 | 1 | kind, 1 for a card |
| 2 | 1 | the highest version this app can do |
| 3 | 16 | the call's id, random, made by the server when the call begins |
| 19 | 16 | the channel's id |
| 35 | 16 | the member's id, for a person or a bot; for spoken text the id of the member it speaks for |
| 51 | 1 | role: 1 person, 2 bot, 3 spoken text |
| 52 | 1 | app: 1 installed app, 2 browser, 3 program on or beside a server |
| 53 | 1 | abilities: 0 today; a bit that is not known is ignored |
| 54 | 32 | the X25519 public key made for this call |

`card_id = SHA-256("slim-m call card id v1\0" || card)`.
Everything that uses a card id, the words included, therefore covers every field.

The vouch travels beside the card: 64 bytes, Ed25519 ([RFC 8032](https://www.rfc-editor.org/rfc/rfc8032)), by the server's identity key (decision 0112), over `"slim-m call card vouch v1\0" || card`.
That key already signs three formats for connections, each with its own context text; no text of one is a valid text of another.

An app accepts a card only if all of this holds, checked in this order:

1. The length is 86, the version 1, the kind 1, and the highest version not below the version.
2. The role is known and fits the app: a person has 1 or 2, everything else 3.
3. The call and the channel are the ones it is in.
4. The X25519 key is not one of the few that give everybody the same secret.
5. The vouch is valid for the identity key the app has pinned.

There is no lasting device key and no signature by one.
What is lost: friends cannot be warned about a new device, and adding it later needs version 2 of the card, so it would work only in calls where every app can do that.
What is won: no field that every app must check and nobody uses, and no question at every new phone.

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
The same number with the same secret is a repeat and does nothing, not even install the key again; with another secret it is refused.
The two card ids matter: the shared secret of a pair is the same in both directions, so without them a server could send somebody's own message back to them.

### 5.3 From the secret to the keys

HKDF-Expand with SHA-256 ([RFC 5869](https://www.rfc-editor.org/rfc/rfc5869)), 32 bytes each; the secret is random, so the extract step is not needed.

- `media_key` with the label `slim-m call media v1`, given to LiveKit for that person in slot `key number mod 16`.
- `caption_key` with the label `slim-m call caption v1`, set aside for section 9 and used by nothing.

The info is ASCII text: `label || " " || sender's card id as 64 hex digits || " " || key number as 8 hex digits`, in lower case.
So a secret that somebody passes off as their own gives other keys than the true sender's.
It is text and not raw bytes because the Dart library takes only text there.

LiveKit derives its AES key from `media_key` once more, with the settings of section 11.

### 5.4 The call words

Nobody has to use them, and they are the same for everybody in the call.

1. Sort the card ids of the people in the call. Bots and spoken text are left out, because they are sent nobody's secret.
2. `digest = SHA-256("slim-m call code v1\0" || count as 2 bytes || ids)`.
3. `salt` = the first 16 bytes of `SHA-256("slim-m call code salt v1\0")`.
4. Argon2id, version 1.3, with 64 MiB, 2 passes, 1 lane, gives 16 bytes.
5. The first 88 bits, 11 at a time, pick 8 words of the list that decision 0112 uses.

The app computes them only while the details are open.

What they prove: everybody who reads the same words sees the same list of people, with the same keys.
They do not prove that nobody else listens: somebody who should not be there but is in everybody's list gives the same words to all.
The words are therefore always shown under the list and the number of people they cover.

How strong they are: a server between two people chooses a false card for each of them, so it can look for any two sets that give the same words.
That takes about 2^44 slow tries on each side, not 2^88.
It can only start when both real cards are there, so it would have to finish during the call, at 64 MiB of memory for every try.

### 5.5 Limits and versions

- At most 50 people and 14 bots or spoken texts, so 64 cards. Section 6 says how the limit is kept.
- One person has one card in a call; a newer one replaces it.
- An app drops a kind of message it does not know and carries on.
- A change to any byte above is version 2, and a call uses one version from start to end. If the server changes an app's highest version on the way, its card id changes, and no secret for that card opens.

## 6. How a call goes

**Joining.**
The app asks to join and says which versions it can do.
The answer holds a media token, whether the call is encrypted, the call's id and everybody's card.
While LiveKit connects, the app makes its key pair, sends its card for the vouch, and sends its own first secret, which it uses at once; the others answer the new card with theirs.
In a direct call the caller's card travels with the ring; the other app gets its own ready while it rings and sends it with the answer, so that a phone that only rings gives nothing away.
The server vouches only for the member who is signed in, and only for the channel they were let into.

**Fifty people.**
There is no such limit in the code today: `user_limit` is 0 for none, or up to 99, and managers pass it.
For an encrypted call the server needs one of its own, counted over the cards of people, checked when a token is asked for and again when a card arrives, and true for managers too.
The 51st person sees "This call is full. Encrypted calls hold 50 people."
Normal calls stay as they are.

**Who gets a secret.**
Only a card with role 1 that passed every check in 5.1 and whose owner is shown in the call's list.
In direct and group calls it must also be a member of that conversation as the app itself knows it.
A bot's card, or a participant of the media server without a card, is never sent one.
Every new card of a person is shown as somebody joining, also when they are muted or were there a moment ago.

**New secrets.**
A sender makes a new secret after somebody leaves, is removed or gets a new card (changes within one second are taken together), after somebody joins (at most once in 10 seconds; in between, a newcomer gets the newest one), and every 10 minutes.
Except for the first, it is used one second after it was sent.
A newcomer is never sent an older one, so at worst they can decrypt the 10 seconds before they came, and only with a recording of the sealed data.

**Slots.**
A sender puts its own new key into LiveKit only at the moment it begins to use it, and then moves its running tracks to that slot.
If it were put there earlier, a track published in that second would already use it.
A receiver puts a key in as soon as it opens the message, and overwrites the slot before with random bytes 10 seconds after the first new one is due.
When a card changes or goes, all its slots are overwritten at once.
Slots are never needed twice in that time: at most one new secret a second and 10 seconds of keeping use 12 of the 16.

**Lost messages.**
The server keeps in memory, for each running call, the newest sealed message for each pair and each sender's newest number: at most about 350 KB for 50 people.
It hands them out when a card arrives, on reconnecting and when asked, and names the newest numbers in the answer to the heartbeat that every app already sends every 15 seconds.
An app finds out what it lacks by comparing these numbers with its own, never from LiveKit's events (section 11).
New secrets go out as one event for each sender that holds all the boxes, and each connection passes on only its own box.
One event for each pair would be 2,450 for one change among 50 people: more than twice what the ring for lasting events holds (1,024), and more than half of the ring for passing ones (4,096).
They use the ring for passing events, where a slow connection skips ahead instead of being closed; cards, "left" and "replaced" use the lasting one.

**When a secret is missing.**
The tile of that person says "Can't decrypt", and the app asks again after 1, 2, 4, 8 and 16 seconds, then every 30.
The call goes on for everybody else.
Only if other people are there and nobody's secret has arrived after 10 seconds does the app join again by itself, once, with a new card; after that it shows a button.

**Leaving.**
The app forgets its key pair and every secret.
Only the server's word that somebody left, was removed or was replaced counts as leaving; being absent from a list does not.
A removed person can go on decrypting for about two to three seconds: the news has to arrive, changes are gathered for a second, and the new secret is used a second later.
The person stays in the list as "leaving" until then.
An app that dies without a word is given up by the server after 40 seconds, or two minutes while the media server still sees it.

**Reconnecting and restarts.**
A short break changes nothing: the card and the secrets stay, and the app fetches what it missed.
An app that was restarted has a new card; key numbers count from 1 again, because they belong to a card.
After a restart of the server the apps send their cards and newest secrets again, and the server knows the call's id from its own vouches.
For the first minute it calls nobody gone; whoever has not come back by then has left.

**Several devices.**
A member is in one call on one device, as now.
Joining on a second device replaces the card, and the first device stops, says "You joined on another device", and never joins again by itself.

**Encrypted stays encrypted.**
When an encrypted call begins, the app notes for itself that it must be encrypted, and takes that note along when it reconnects, joins again or is moved to another channel by a moderator.
If the server then answers with anything else, the app stops before it sends any sound and asks: "This call isn't end-to-end encrypted", with Join and Leave.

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
| Tapping the lock or the call's name | The list of people, "3 people.", the 8 words, and "Everybody in this list must see the same words." with a button "Words match"; then what is not covered | "The Space's server can hear this call." |
| Any card changes after "Words match" | The mark goes away and the details say "The list changed. Compare again." | - |
| A person's card is new | "Ben joined", also when they are muted | As today |
| Captions button | Shown but off: "Not available in encrypted calls" | As today |
| A person's key has not arrived | On the tile: "Connecting", and after 5 seconds "Can't decrypt" | - |

The lock is drawn by the app from its own state: this app encrypts what it sends, and refuses a person's stream that is not encrypted.
It is never drawn because the server says so.
On a narrow window the details open as a sheet, on a wide one beside the call, following [the surface rules](design/desktop-vs-mobile.md).

### 7.4 What bots do

| | Encrypted call | Normal call |
| --- | --- | --- |
| Music and video bots | Play. They have a card with role 2, send their secret to everybody and are sent none | Play |
| A bot that cannot encrypt yet | Open question (section 14); recommended: it cannot join and gets the reason | Plays |
| Bots and modules that listen | Do not hear; asking for call audio is refused with the reason | As today, with consent |
| Spoken text (`/tts`) | Speaks, with a card of role 3. The server knows the text, because it is a message | Speaks |
| Voice commands ("hey space") | Off, because the server would have to hear | As today |
| Bots over the Discord-compatible API | The bridge has the card. Sound between the bot and the bridge is readable to the server that runs the bridge; the bot hears nothing | As today |

Discord asks the same: since March 2026 a bot without DAVE cannot join (reported by Help Net Security).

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
| A direct call to somebody who has only an older app or the browser open | It rings. When they answer, both sides are asked before any microphone opens: "This call can't be encrypted." with "Call without" and "Hang up". If both agree, a new, open call begins |
| The same, and this app has had an encrypted call with that person before | "Call without" is not offered: "Ask them to open the slim-m app." |
| A direct call where one device of the other person can decrypt | It rings everywhere, and answering there is encrypted |
| A group call with an older app | The call stays encrypted, and that person is told to update |
| The transition is over (all supported apps can decrypt) | "Call without" goes away in the app itself, not by a setting on the server |

A server could claim that the other person's app is old in order to get an open call.
It can do that only with people who never had an encrypted call before, and not unseen, because both are asked.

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

Teams, Zoom, Meet and Webex make the same trade as our first step, and FaceTime shows that the later one works.
The options that were not chosen are in the decision record.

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

**LiveKit's settings.**
Read in livekit_client 2.13.1 and in the source of webrtc-sdk m150.

| Setting | Value | Why |
| --- | --- | --- |
| `sharedKey` | false | One key for each person |
| `keyRingSize` | 16 | The key number's slot |
| `ratchetWindowSize` | 0 | We send new secrets; LiveKit's default tries 16 derived keys for every bad frame |
| `keyDerivationAlgorithm` | HKDF | The default, 100,000 rounds of PBKDF2, would run 49 times for every change among 50 people |
| `discardFrameWhenCryptorNotReady` | true | Drops less than its name says: in that source only empty frames. A cryptor that is attached but not switched on still lets frames through open |
| `failureTolerance` | -1 | A wrong key then gives no event. With a positive value failures add up, no success resets them, and at the limit the person is not decrypted until a new key comes |

- `BaseKeyProvider.create` has no parameter for the derivation, and `BaseKeyProvider` keeps a copy of every key. We therefore make WebRTC's own `KeyProvider`.
- LiveKit attaches no cryptor when the server's answer says "none" or the codec is AV1. We therefore attach the cryptors ourselves, whatever the answer says: attach, switch on, set the slot, and only then let the track carry sound or picture. If any step fails, or the codec is AV1, the track is stopped.
- Overwriting a slot goes straight to WebRTC's provider. Through LiveKit's class it would also change the slot that the next track uses.
- Overwriting ends the use of a key. It does not promise that no copy is left in the app's memory.

**What the app's WebRTC build needs.**
These changes in [webrtc-sdk, branch m150_release](https://github.com/webrtc-sdk/webrtc/commits/m150_release) must be in every platform's build before a lock is shown:

| Change | Date | Without it |
| --- | --- | --- |
| #297, checks frames that the server marks as its own | 2026-10-06 | A server may be able to play its own sound to people in an encrypted call |
| #311, keys no longer written to the log | 2026-10-13 | A debug log that somebody sends us could hold keys |
| #324, drops frames that are too short | 2026-11-02 | A broken frame is handled badly |
| #327, H.264 key frames | 2026-11-03 | H.264 pictures may fail |

In the LiveKit SDK, two pull requests were not merged on that day: [#1353](https://github.com/livekit/client-sdk-flutter/issues/1353) (running tracks follow a new key slot by themselves) and [#1366](https://github.com/livekit/client-sdk-flutter/issues/1366) (early state changes are missed).
The order in section 6, first the key at the moment of use and then the slot of every running track, is right with and without the first one.

## 12. What the media trial has to answer

1. Does every frame of a person leave encrypted, also the VP8 backup of an H.264 share, the sound of a share and a track published in the middle of a call?
2. Can the server's answer switch encryption off, as [the research of 2026-12-24](research/e2ee-calls-2026-12.md) read in the source? Does attaching the cryptors ourselves close that, and does no frame leave between attaching and switching on?
3. Is AV1 always refused? LiveKit sends it open.
4. Does a new key slot take effect on every platform without a gap in the sound, also for a track published in the second before the change?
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
| 3 | Somebody between app and server, such as Cloudflare, swaps keys | The vouch stops one who can only change data. One who reads the sign-in can ask the server for a vouch as that member, and is then as strong as the cheating server in 4 |
| 4 | The server swaps keys and sits in the middle | Nothing by itself. The words differ, if people compare them |
| 5 | The server adds a hidden listener to the media room | It gets sealed frames and no key; an app gives keys only to cards of people it shows |
| 6 | The server adds a made-up member | The words do not show it, because everybody sees the same list. The list does: every new card is shown as somebody joining. In direct and group calls the app refuses anybody who is not in the conversation |
| 7 | The server adds a second device of a real member | It replaces that member's card. Their own device stops and says "You joined on another device", the others see them join, and the words change |
| 8 | The server says that the call is normal | No lock, and the app asks before joining a place that was encrypted before |
| 9 | The server says that the other person's app is old | Both sides are asked and see no lock, and it is not offered after an encrypted call with that person. During the transition nothing more |
| 10 | The server's media answer switches encryption off | The app must ignore it and stop the track; depends on section 12 |
| 11 | The server plays sound of its own as a person | Frames of people without a valid seal are dropped; depends on change #297 |
| 12 | The server plays sound of its own as a bot | Refused if bots must encrypt, as recommended; but the server can always make up a bot with a card of its own. It is shown as a bot |
| 13 | The server repeats an old key message | Older numbers are dropped, and a new call has new keys |
| 14 | The server sends somebody's message back to them | The card ids inside do not fit |
| 15 | A key message is passed off as another sender's | It does not open with that sender's key |
| 16 | A bad public key that gives a known secret | Refused by check 4 |
| 17 | A signature that is changed but still valid | Strict checking refuses it, and nothing depends on a signature being unique |
| 18 | A vouch is used for another purpose | Every signature has its own label |
| 19 | A member records the call | Nothing can stop that |
| 20 | A member passes the keys on | Nothing. They could pass the sound on as well |
| 21 | A member and the media server together speak as another member | Possible, because a receiver of a secret can also seal with it. Discord's protocol has the same limit |
| 22 | The media server repeats a frame of the last minutes, or shows a person's camera as their screen share | LiveKit checks neither. A new secret every 10 minutes limits the first; the second stays within what that person sends |
| 23 | A member sends different pictures to different people | Possible, and found in Discord's review as well; it harms no secret |
| 24 | A removed member goes on listening | For about two to three seconds, until the new secrets are used, and only if the server helps |
| 25 | A newcomer decrypts what was said before | At most 10 seconds, with a recording of the sealed data |
| 26 | A phone is stolen later | Call keys were never on disk, and old ones were overwritten during the call |
| 27 | A device has spyware | Nothing. It hears what the person hears |
| 28 | Keys end up in a log, crash report or debug log | Change #311, no key in our own log lines, and a test that searches the logs |
| 29 | The server delivers a changed web page | Nothing in the browser; the details say so |
| 30 | A changed app is released | Signed releases and public source; nothing stops somebody who holds our release keys |
| 31 | The server drops messages so that a call never works | It can always refuse service. "Can't decrypt" is shown, and the app never falls back to open |
| 32 | The server hides that somebody left | They stay visible in the list and are still sent new secrets |
| 33 | Somebody floods the call with cards or messages | 64 cards, one kept message for each pair, size limits and the existing rate limits |
| 34 | People join and leave quickly, 50 at a time | Changes are taken together: at most one new secret a second for leaving, one in 10 seconds for joining, and one event for each sender |
| 35 | Speech is guessed from the size and timing of the data | Nothing special is done. Opus with a varying rate gives something away; Discord has the same limit |
| 36 | An imitated voice reads the words aloud | Whoever is in the middle can imitate voices in the call; compare in person or over another service |
| 37 | The random numbers of a device are bad | The system's generator through libsodium; nothing beyond that |
| 38 | The computer's clock is wrong | No rule depends on the time of day |
| 39 | An administrator switches a busy channel to normal | True only for the next call, and then the app asks once |
| 40 | Somebody thinks the chat in the call is encrypted too | The details name what is not covered |

## 14. Open questions, with a recommendation

| Question | Recommendation |
| --- | --- |
| Do new voice channels start encrypted once the browser can join? | Yes, except in a Space that writes transcripts for every call |
| May an administrator forbid encrypted calls for a whole Space? | No switch at first. The channel setting is enough, and direct calls are never captioned anyway |
| Show the words in the first release? | Yes, inside the details; only they show swapped keys |
| May a bot that cannot encrypt play into an encrypted call, marked "Not encrypted"? | No. Our own bots learn it first, before channels can be set to encrypted; other bots play in normal channels |
| Encrypted calls hold 50 people. What about the 51st? | They are told that the call is full. Bigger channels stay normal until 50 people have been measured on an older phone |

## 15. Building it

### Server

- Migration 0430: `channels.call_encrypted`, 0 or 1, default 0. Migration 0431: the running call's own value in its `voice_sessions` rows, so that a restart does not change a running call. No table ever holds a card or a key.
- `PUT /channels/{id}/voice/card`: takes the card, gives back the vouch, everybody's cards and the kept secrets for it.
- `POST /channels/{id}/voice/keys`: one key number and up to 50 sealed messages, each with the receiver's card id. `GET` on the same path gives the kept ones for this card.
- `POST /channels/{id}/voice/keys/wanted`: asks named senders to send again.
- Live events to people in the call only: card, left, replaced, keys, keys wanted. The heartbeat's answer names each sender's newest number.
- The limit of 50 people, and the first minute after a restart, as in section 6.
- The join request says which versions the app can do. The answer says whether the call is encrypted, or refuses with a reason of its own.
- Transcription, module call audio and voice commands refuse an encrypted call in one place, beside `is_community_voice`.
- Each route comes with `schema/openapi.yaml` and its client binding.

### Client

- A new package `call_keys`, without Flutter: cards, messages, code. It checks `vectors.json` in its tests.
- In `rtc`, a class with a host of closures: the state of section 6, the cryptors of section 11, and the rule that a person's track is sealed or stopped.
- In `api`, the routes. In `app`, the lock, the details, the question before an open call, and the channel setting.

### Tests

- The vectors in Rust and Dart.
- The state of section 6 with a made-up clock and a network that loses, repeats and reorders messages; one run of 50 people.
- One server test for each refusal: a card for another member, channel or call, a bot asking for keys, an old app, a listener, the 51st person.
- A track published in the second between sending and using a new secret, with and without LiveKit #1353.
- A connection that falls behind the event ring, and a server restart in the middle of a call.
- End to end in two apps: the media server's own recording must not be playable, and no key may appear in any log.
- A test that fails if any track of a person in an encrypted call has no seal.
- Pictures of every state in section 7.3 at every shipped size.

### Order

1. A second look at this page, corrected after the first independent review.
2. The media trial's answers, and WebRTC builds that hold the four changes.
3. `call_keys`, the server's part and the state machine; hidden, no lock.
4. Direct and group calls between installed apps.
5. Our bots, spoken text and the bridge send encrypted.
6. The channel setting, with captions and bots as in section 7.
7. The browser, then the new default for channels.
8. Later: captions on each speaker's device.

### What needs a real phone

- Answering an encrypted call from the lock screen, on iPhone and Android.
- Switching between Wi-Fi and mobile data, and an app in the background for ten minutes.
- Sharing the screen from an iPhone, which runs in a process of its own.
- Heat, battery and picture quality with many people on an older phone.
- Bluetooth and the car, where a gap at a key change would be heard first.
