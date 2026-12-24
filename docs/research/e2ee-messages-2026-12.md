# End-to-end encrypted private messages for slim-m

Date: 2026-12-24.
Status: research for the backlog, nothing decided, nothing built.
Scope: direct messages and group direct messages (up to 10 people); calls are in [the calls report](e2ee-calls-2026-12.md), the identity keys in section 2 are shared.
Code read at `origin/main` 7bdd23601; web sources are listed in section 12, with what could not be opened.
Sizes are relative scope (S small, M medium, L large), not dates.

## 1. Short answer

- Build it as a switch per private conversation, in the installed apps first, and make it the default for new private conversations only after it has run without unexplained failures.
- Do not use MLS or Signal's protocol for messages. Use the simpler shape Keybase documented: one key per conversation, sealed to each person, and one key per person, sealed to each of their devices.
- The reason is the owner's own rule, "nobody should log in and find a screen of unreadable nonsense": here the server can check, before it accepts a message, that a key box exists for every participant. It cannot open the boxes, but it can refuse a message somebody would have no key for.
- The price is stated plainly in section 3: a thief who gets the keys of one device can read the old messages too, until that device is removed for the new ones.
- Search, voice message transcripts, link previews, reports, several devices and history on a new device can all stay. They move from the server to the app.
- Bots, server commands, server polls and reading in old apps do not work in an encrypted conversation.
- Channels stay readable by the server.
- This does not answer the slim-m Cloud worry on its own. Two Spaces on one machine still share it for channels, files and calls, so the walls between Spaces and encryption of the databases are still needed.

## 2. Identity keys (shared with calls)

- **Person key.** One random 32 byte seed per account and per Space, made on the first device and never seen by the server.
  Two keys come from it: an Ed25519 key that signs the person's list of devices, and an X25519 key that receives conversation keys.
  Per Space, so two Spaces cannot tell from the keys that an account belongs to the same person.
- **Device key.** One Ed25519 signing key and one X25519 key per installed app, made there and never copied.
  It is not the push key (`client/packages/platform/lib/src/device_push_keys.dart`), which stays as it is.
- **Device list.** A numbered statement "these are my devices", signed by the person key. An app refuses a lower number than it has already seen, and keeps removed devices so that old signatures can still be checked.
- **Server.** It stores public keys, signed lists and sealed boxes. It cannot open a box and cannot add a device.
- **Calls** use the device keys: a call key is signed by the sending device and sealed to every device in the call.
- **Messages** use the person key: a conversation key is sealed to each person, so a new device of theirs opens everything at once, without help from the other side.
- **First contact** is trusted silently and pinned, like the server key in decision 0112. A server that lies at the very first contact is only found out by comparing codes.
- **Comparing codes: not five words.** Decision 0112's five words hold 55 bits. That was meant for one fixed server key.
  For a string made from two people's keys, a server in the middle chooses both false keys and needs only a collision: about 2^28 tries on each side, which a laptop can do.
  Use a QR code with the full hash, and 12 words (132 bits) for reading aloud. This corrects phase 2 of the December plan and applies to calls as well.

### Adding a device

1. Sign in on the new device with the password, as today.
2. The app shows "Approve this device" with a QR code. An old device scans it, or both show the same short code and the old one confirms.
3. The old device adds the new one to the signed list and seals the person key to it. Every encrypted conversation is then readable, including the old ones.
4. All other devices of the person get a notification that a device was added.
5. Without an old device, the recovery code does the same.

### Losing a device

Removing a device makes a new generation of the person key, sealed to the remaining devices; the old seed is encrypted under the new one, so history stays readable (Keybase does exactly this).
Conversations then get a new key before the next message.
The old generation signs the new one, so other people see nothing alarming.

### Recovery without email

- When encryption is first switched on, the app makes a recovery code of 12 words (128 bits) and offers to save it in the password manager or as a file. The server stores the person key sealed to that code.
- People do not keep such codes. So the installed apps should also keep a copy where the platform already protects it end to end: iCloud Keychain on iPhone and Mac, and Block Store on Android when `isEndToEndEncryptionAvailable()` says yes.
  Apple keeps the account key for iMessage in iCloud Keychain in the same way.
- An **admin reset code** (`crates/slimm-server/src/store/recovery.rs`) resets the password and ends all sessions. It must not touch keys.
  - Signing in again on the old phone: nothing is lost, provided the app keeps its keys when the server ends the session. Only a deliberate "Sign out and forget this device" may delete them.
  - Signing in on a new phone: approve from an old device, or the recovery code.
  - Neither: the person starts with a new person key. Others see a clear notice and must confirm once before they write again. That notice is what stops an admin from resetting a password and quietly posing as somebody.
- **The other person can give the history back.** Their app still holds the conversation keys. "Ask Anna to share the earlier messages" seals them to the new person key after Anna confirms, with the warning that she should be sure who is asking.
- A trap in the code: on a first launch after a reinstall, `client/packages/app/lib/src/providers/fresh_install.dart` clears the key stores on platforms where the keychain outlives the app. The person key must be exempt, or a reinstall on iPhone throws it away.

## 3. Protocol: what exists and why this choice

| Library | State on 2026-12-24 | Licence | Audit | Web |
| --- | --- | --- | --- | --- |
| OpenMLS (Rust) | 0.10.0 on 2026-12-22; seven advisories since September 2025, two of them high | MIT | SRLabs, May 2026: 8 issues, 1 high, all but one low fixed | compiles to wasm; that target is built in CI but listed as not supported |
| `openmls` on pub.dev (Dart) | 4.2.0 on 2026-12-14; nearly all commits by one person | MIT | none found | 963 KB compressed wasm; dart2js yes, `--wasm` no |
| mls-rs (AWS) | 0.58.2 on 2026-12-19 | Apache-2.0 or MIT | its README: no full third party audit yet | wasm builds; no Dart package found |
| libsignal | used by Signal's own apps; "use outside of Signal is unsupported" | AGPL-3.0 | not looked up | not looked up |
| `libsignal_protocol_dart` | 0.8.2 on 2026-06-20 | GPL-3.0 | none found | yes |
| vodozemac (Matrix, Rust) | 0.12.0 on 2026-12-02 | Apache-2.0 | Least Authority, one audit | through its Dart package |
| `vodozemac` on pub.dev | 0.10.0 on 2026-11-24 | AGPL-3.0 | none found | yes |
| `pinenacl` and `cryptography` (Dart) | already in slim-m, already in the web build | passed the repository's licence check | not looked up | yes, no extra download |

AGPL and GPL packages do not fit the PolyForm Noncommercial licence of slim-m, so libsignal and both ready-made Dart packages for Signal and Matrix are out unless the licence changes.
The OpenMLS wasm would be a separate file, so today's budget check would not see it: `scripts/check-web-bundle-budget.sh` measures only `main.dart.js` (3.4 MB).

### Why not MLS, which the December plan chose

- RFC 9750 says it directly: a new device "will not gain access to the history", MLS "does not provide direct support for restoring history", and adding it "may reduce" the two guarantees MLS is chosen for. The owner wants history on a new device, so slim-m would pay for MLS and then give most of it away.
- MLS keeps state that moves forward with every message. When the server is put back to a backup, or a phone is restored, the two sides disagree and the group must be rebuilt. slim-m has backups, moves between machines and a planned second copy, so that will happen.
- One OpenMLS advisory from October 2026 describes a rejected message that can block later messages from the same sender. It is fixed, but it is the exact failure this owner fears.
- An iPhone notification extension would need the same moving state as the app, at the same time.
- MLS is built for large groups. Here the limit is 10 people.

### What we use instead

- Conversation key: 32 random bytes with a random id, made by an app, sealed to the person key of each participant.
- Message: encrypted with that key (XSalsa20-Poly1305, which the iPhone extension can already compute) with a random nonce.
- Signature: the sending device signs the text together with the conversation, the message id, the sender, the key id and the kind (new, edit, transcript).
- A new key is made when somebody leaves, when a device is removed, and when a person key is replaced.
- Every stored item carries a version number, so MLS or a post-quantum scheme can replace the key exchange later without touching old messages.

### What this gives up

- **No forward secrecy for history.** Whoever takes the keys from a device can read the old messages the server still holds. Keybase says the same of its chat, for the same reason. WhatsApp and Signal also keep history on the device, but their servers do not keep it for years.
- **No self-healing.** After a silent theft the thief reads on until the device is removed. MLS would heal after a while.
- **No deniability.** Signatures prove who wrote what. That is what makes reports safe from forgery.
- **It is our own composition of standard parts.** The parts and the layout are known, but nobody has reviewed ours. A written specification and one outside review are a condition for making it the default.
  Keybase's design was reviewed by NCC Group in 2018 and 2019 (report not opened), and a 2024 paper studies its message encryption (eprint 2024/799, not opened). Read both first.

## 4. How others do it, and what went wrong

| | New device | Lost everything | Web | Checking keys |
| --- | --- | --- | --- | --- |
| WhatsApp | the phone sends an encrypted bundle of recent chats | optional encrypted backup, since October 2025 with a passkey | yes; Code Verify, a browser extension, compares the page with a published hash | key directory with a public log |
| Signal | the phone sends an archive under a one-time key; media up to 45 days | optional backup with a 64 character key; "Signal cannot help you recover it" | no web client that I know of | safety numbers |
| iMessage | Messages in iCloud | Apple can help only when iCloud Backup holds a copy of the key | none that I know of | account key in iCloud Keychain signs the devices, plus a public log |
| Matrix (Element) | verify with another device or the recovery key | key backup on the server, needs that key | yes | devices signed by the person's key |
| Discord | calls only | nothing to recover | yes, for calls | optional code comparison |

- **Unreadable history.** Matrix's collecting issue for "Unable to decrypt" was opened in April 2022 and is still open. Its text says the usual cause is that the reader never got the key.
  Another issue shows key backups with a wrong checksum: the key was there and still did not open.
  Lesson: check on the way in, read every backup back after writing it, and never let a message be stored that somebody has no key for.
- **Verification nobody does.** In a 2017 study 14% of participants found and completed the check on their own, and 79% when told to look for it.
  Lesson: devices must be approved as part of signing in, and nothing may depend on people comparing codes.
- **Half-verified devices.** Element announced for April 2026 that devices not signed by their owner no longer get keys.
  Lesson: have no such state from the first day. A device is approved, or it shows one clear screen.
- **Discord** encrypts calls and says: "We have no current plans to extend E2EE to text messages", because many features assume the text is readable.

## 5. What happens to each feature

| Feature | In an encrypted conversation |
| --- | --- |
| Writing, replies, edits, delete, reactions, pins, unread counts | Work. The server sees that a reaction or pin happened, on which message and with which emoji. |
| Search | On the device. See below. |
| Voice messages and transcripts | Work. The sender's app makes the transcript. |
| Link previews | The sender's app makes the card. Readers contact nobody. |
| Photos and files | Work from step 4, encrypted before upload. The server cannot shrink photos or make thumbnails, so the app does. |
| Notifications with text | iPhone and Android from step 3. Until then "New message from Anna". |
| Reports | Work, and the server can check them. |
| Several devices, history on a new device | Work. |
| Retention | Works. The server deletes what it cannot read; apps delete their copy when told. The Space window covers private messages today and still would. |
| Bots, slash commands, server polls, `/tts` | Do not work. A conversation with a bot, a group with a bot in it, and everything through the Discord-compatible API stay readable by the server and cannot be switched. |
| Forwarding | Out of the conversation: the app sends the text anew after a warning. Into it: the app copies and encrypts. |
| Reading in the browser | Not in the first steps. See section 6. |

### Search

- `client/packages/data` keeps messages in an encrypted database (decision 0042). The library it uses is built with FTS5, but the client has no text index yet.
- The app keeps only the newest 1000 messages of a channel (`retention_policy.dart`). For encrypted conversations it must keep all text, or fetch and open the rest in the background after a new sign-in.
- The search page shows server results and device results in one list. While the background work runs it says "Search goes back to March 2026 on this device".

### Voice message transcripts

- The app sends the voice message at once, then makes the transcript and adds it as a signed addition. Every reader gets it, also those whose device could not make one, and it can be searched.
- `sherpa_onnx` (Apache-2.0, 2.0.4 of 2026-12-09) covers all six platforms. A Whisper base model is about 60 MB, the tiny one 32 MB, downloaded once after asking.
- Our own measurement: the English base model made 8.7% word errors and took 3.6 s for a stretch of up to 30 s on one core of the home server (`docs/research/transcription-models-2026-12-02.md`). A five minute message is about ten such stretches. **Phones are not measured**, and that is the first thing to do.
- Fallback with a clear label: "Let the server transcribe this one" sends that single recording to the listener that exists today. It is never automatic.
- WhatsApp also makes its transcripts on the device.

### Link previews

- The sender's app fetches the page and puts title, text and a small picture inside the encrypted message. Signal does it this way, through a proxy that hides the sender's address.
- slim-m would fetch directly. The site then sees the sender's address, usually the site they just copied the link from. Private and local addresses must be refused, as decision 0019 does on the server.
- A browser cannot fetch other sites. There a button "Add preview" asks the server, and says that the server then sees this one address.
- The setting that turns previews off for a Space keeps working.

### Reports that cannot be forged

- The report sends the opened text of the chosen message, its signature and the message id. The server checks the signature against the sender's device list and marks the report "Checked: sent by Anna from her phone".
- An app shows no message whose signature is wrong, so nobody can send something that is visible and cannot be reported.
- This replaces the "message franking" of the December plan. Franking keeps deniability but needs more parts, and deniability is not a goal here.
- `ephemeral_report.rs` already takes text supplied by the reporter's app and says so in the queue. That is the pattern to copy.
- Moderators see only what a participant hands over, as with private messages today.

### Notifications

- The server already seals a push to each device (`crates/slimm-server/src/push/envelope.rs`), about 4 KB at most for Apple.
- The sender adds a second small ciphertext with the first 200 characters, spoilers masked. The server puts it in the sealed envelope unread.
- The app stores conversation keys in the keychain group that the iPhone extension already shares (`PushKeychain.swift`). On Android the background isolate opens it in Dart.
- When the key is missing or the text does not fit, it says "New message from Anna". The server knows the sender, so the name is always right.
- Mentions: the server cannot read them, so the app sends the list of mentioned people beside the message.

### Editing, export, blocking, moving, copied people

- **Editing.** A new signed ciphertext with a rising revision number; apps refuse an older revision. `message_edits` keeps the earlier versions, still encrypted, and the app opens them for the edit history.
- **Export.** The server's archive (decision 0084) holds the ciphertext. The app gets "Save my private messages", in the same format, readable, made on the device.
- **Blocked people.** The block is enforced on accounts and stays on the server, unchanged. Somebody blocked can no longer ask for the other's device list.
- **Moving a Space.** Ciphertext, public keys and boxes are in the database and move with it. Keys belong to the account, not to the address or the machine, so nothing changes for people.
- **Going back to an older backup.** Key ids are random and not counted, so nothing collides. Apps that hold a newer key or device list upload it again.
- **Copied Discord people.** They have no app, hence no keys, and cannot be written to privately. Private messages are never copied (decision 0152). Claiming moves old channel messages to an account that already has its own keys, so nothing changes.

### What the server still sees

- Who talks with whom, when, how often, from which device and address, and roughly how long each message and file is.
- Group names and pictures, reactions, pins, read positions, mentions, replies and blocks.
- Everything written before the switch, unless it is deleted.

## 6. The web client

- The server delivers the web app each time it is opened. A server that wants the messages can deliver a changed app. No key storage in the browser fixes that.
- Browsers are working on a fix (WAICT): in May 2026 an early prototype behind a setting in Firefox Nightly. Nothing to build on yet.
- Safari deletes a site's storage after seven days of browser use without a visit to that site, unless it is on the home screen. A browser would often ask for approval again.
- First: the browser shows the conversation with one panel, "This conversation is encrypted. Open it in the phone or desktop app", and never a list of locked messages.
- Later: an approval per browser, with this text: "In a browser, the server also delivers the app itself. Whoever runs the server could change it and read these messages. Use an installed app if that matters to you."
- Then the device key is a non-extractable WebCrypto key, opened text stays in memory only (decision 0042: the web database is not encrypted), and search covers only what was loaded.
- The other participants see "Anna also reads this in a browser".

## 7. When it fails

Rules: never show ciphertext, never one error per message, always one next step, and never hide that something is missing.

| Situation | What the person sees |
| --- | --- |
| Key is still loading | Nothing for 3 seconds, then one line "Opening 4 messages" |
| Device not approved yet | One panel in place of the conversation: approve on another device, enter the recovery code, or start fresh |
| Started fresh | One folded row: "Messages before 24 December are locked", with "Ask Anna to share them" |
| One message is damaged | "A message from Anna could not be opened", with "Ask again"; her app sends it anew |
| A participant's app is too old | Switching on is refused: "Ben needs to update first" |
| An old app opens it anyway | The server sends it a fixed sentence, "Update the app to read this", in place of the ciphertext |
| Somebody has a new person key | A notice at that point of the conversation, and one confirmation before the next message is sent |

Three checks hold this up:

1. The server refuses a message unless its key has a box for every current participant, and refuses a key that was closed because somebody left. The app makes a new key and sends again without asking.
2. After writing a box or a backup, the app reads it back and opens it before it relies on it.
3. Apps count failures by kind, with no content, for the diagnostics page. The gate for the default is 30 days without an unexplained one.

The server cannot see whether a box is good, only that it is there. A faulty app could still write a bad one, which is why "Ask again" exists.

## 8. What the December plan got right, and what changes

- Right: opt-in, identity keys first, channels excluded, bots out, reset gives a new identity, `is_encrypted` already respected by server search, text extraction and voice transcripts.
- Changed: MLS to sealed conversation keys; "a new device sees only messages after it joined" to full history; five words to 12 words or QR; franking to signatures; the web from "exclude or label" to "exclude first, then label".
- New: old apps would show ciphertext as text, because a message has one text field and nothing on the wire says it is encrypted; the 1000 message limit; the fresh install trap; restored backups.
- Its status line still holds: on 2026-12-02 the owner chose encryption the server can read. This is a later addition for private conversations, not a reversal.

## 9. Steps

| Step | Contents | Size | Risk |
| --- | --- | --- | --- |
| 1 | Identity keys, device approval, recovery, notices (shared with calls) | L | a lost person key; the recovery paths need the most testing |
| 2 | The switch, encrypted text, edits, replies, reports, failure screens, old app guard | L | a mistake here cannot be repaired later, so the specification comes first |
| 3 | Notifications with text on iPhone and Android | M | extension memory and locked phones; real devices needed |
| 4 | Files, voice messages, transcripts on the device, link previews | L | speed and model size on phones; large videos |
| 5 | Search on the device, export from the app | M | size of the local database |
| 6 | Reading in the browser, outside review, default for new conversations | M | an honest text is not a technical protection |

Works from step 2: writing, replies, edits, reactions, pins, several devices, history on a new device, reports, retention, blocking.
Missing until later: text in notifications (3), files, voice messages and previews (4), search (5), the browser (6). The switch must say so before it is turned on.
If that is too little for a first release, build steps 2 to 4 behind a hidden setting and show the switch once they are done. **That is my recommendation**: a chat without photos would be switched off again.

## 10. Switch or default

- First a switch per conversation. Any participant can turn it on, and everybody sees a line at that point.
- Any participant can turn it off. The others' apps ask them once before their first readable message, so the server cannot turn it off silently.
- Default for new private conversations later, when both people have an approved device and a recovery copy, the review is done and the 30 days are clean.
- An administrator may forbid it for a Space, because they answer for it. The default is allowed.

## 11. Why channels stay readable by the server

- The server search, bots, web apps, automatic previews, imports, canvas and moderation of a Space all read the text.
- A newcomer should see what was written before them, and anybody with an invite can join. A key that every newcomer receives protects little, and the operator could simply join.
- Large, changing groups are where key handling breaks most, and where a locked history would hurt most.
- For channels the honest protection is transport encryption, encryption at rest, walls between Spaces and an operator people trust.

Questions for the owner, with my recommendation:
1. History on a new device at the price of forward secrecy? Yes.
2. Show the switch only when photos, voice messages and notifications work? Yes.
3. Keep the browser out at first? Yes.
4. May a Space's administrator forbid it? Yes.

## 12. Sources

Opened: RFC 9750; READMEs, changelog, advisories and version lists of openmls, mls-rs, vodozemac, libsignal and `openmls_dart`, and pub.dev data for the Dart packages; blog.openmls.tech/posts/2026-05-27-independent-audit; book.keybase.io/docs/teams/puk and /docs/chat/crypto; signal.org/blog (a-synchronized-start-for-linked-devices, introducing-secure-backups, i-link-therefore-i-am); engineering.fb.com 2021/07/14 (multi-device) and 2022/03/10 (Code Verify); blog.whatsapp.com/introducing-voice-message-transcripts; support.apple.com/en-us/102651; security.apple.com/blog/imessage-contact-key-verification; matrix.org/blog/2025/11/exclude-insecure-devices; github.com/element-hq/element-meta issues 245 and 2338; discord.com/blog/every-voice-and-video-call-on-discord-is-now-end-to-end-encrypted; hacks.mozilla.org/2026/05/trustworthy-javascript-for-the-open-web; webkit.org/blog/10218; usenix.org SOUPS 2017 (Vaziripour); developer.android.com/identity/block-store; Whisper model sizes from Hugging Face; the build notes of sqlite3.dart.
Seen only as search results: WhatsApp passkey backups and key directory log, Discord's code comparison, WebCrypto support for Ed25519 and X25519.
Could not be opened: the SRLabs report itself (its summary was), the NCC Group report on Keybase, eprint 2024/799, Signal's support pages.
From general knowledge, not checked: Signal's safety numbers and that Signal and iMessage have no web client.
Not measured: speed of signature checks in pure Dart on web and phones, transcription on phones.
