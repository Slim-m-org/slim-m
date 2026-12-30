<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0171 - Calls are end-to-end encrypted with keys that live as long as the call

Status: accepted, 2026-12-27.
The server's part and the app's part without screens and media are built behind a switch that is off.
The specification is [call-encryption.md](../call-encryption.md).

## The question

The owner, 2026-12-27: "i just want to be on par with discord security level", and if Slack and Teams are at about that level, "i am fine with just voice and video if thats reasonable".
Discord encrypts calls end to end and not messages, and Slack and Teams do not encrypt messages end to end either.

On captions the owner asked to look at Teams and then chose: first a choice per channel, later captions made on each speaker's own device, and no helper on the server.

## Decision

- Voice, video and screen shares are end-to-end encrypted. Messages are not, and no personal keys, device approval or recovery codes are built.
- Keys are made for each call and thrown away. There is nothing to set up and nothing to recover.
- Every sender has a secret of their own and seals it for each person in the call with `crypto_box`. No MLS while calls have at most 50 people.
- The server vouches for each person's call key with its identity key (0112). Eight words, which nobody has to compare, show whether everybody sees the same people with the same keys.
- Direct and group calls are always encrypted. The order is: these between installed apps, then the browser, then voice channels.
- Whoever manages the Space can forbid encrypted calls for all of it, from the first release; they are allowed by default. While forbidden, new calls are normal ones and say why, before and during the call. The setting never changes a running call, and an app never shows a lock for a call it does not encrypt itself.
- A voice channel is encrypted or normal, set by whoever manages it. Normal channels keep captions and transcripts (0105, 0113) as they are; encrypted ones have none. New channels begin encrypted from the day the browser can join too, except in a Space that writes transcripts for every call. Existing channels stay as they are.
- A change is true for the next call. A running call never changes, and no message exists that asks an app to stop encrypting.
- Bots are kept out of encrypted calls with a clear message until ours can encrypt, and nobody is offered to switch encryption off for them. Once they can, they play and never get a key to hear.
- A thin layer of our own puts LiveKit's frame encryption on every track instead of LiveKit's manager, which let readable frames out in the trial.
- No platform shows a lock before the media server's copies of its calls were searched and held no readable frame.
- An app that cannot decrypt is not let into an encrypted call and is told why. In a direct call both sides may agree to an open call during the transition, but never with somebody they already had an encrypted call with.
- Encrypted calls hold 50 people.
- The formats leave room for captions from the speaker's device: a key of their own from the same secret, a message kind and an ability bit. They are not built.

## Consequences

- slim-m reaches Discord's level for direct and group calls, and for channels set to encrypted.
- 0105's "the listener is in the call with consent" and 0113's `always` are true only for normal calls.
- Voice commands do not work in encrypted calls.
- A server can claim that its Space forbids encrypted calls. That gives a normal call without a lock, never a false lock.
- Every key message says, sealed, which people its sender sees. If that goes on differing for more than 10 seconds, everybody concerned is told that not all see the same people.
- A server that swaps keys is noticed only by people who compare the words. Discord has the same limit.
- The app gets libsodium as a new native library, and the WebRTC builds must hold four named changes before a lock is shown.

## Considered and left out

- MLS as in Discord's DAVE: right for large groups, but one shared state that all must agree on, for a saving of a few KB per change.
- One key for the whole call: every bot that plays could also listen.
- A helper on the server for captions: a lock with a listener behind it is hard to explain. The owner decided against it.
- LiveKit's own encryption manager: it follows the server's answer, misses the backup stream, and cannot change a key in a running call.
- Encrypting unless somebody turns captions on: the lock would come and go.
- Lasting device keys: a warning for every new phone, for a protection few would use. Adding them later needs version 2 of the card.
