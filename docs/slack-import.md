<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Moving from Slack

The owner of a Space can copy a Slack workspace into it, once, from the export file that Slack gives a workspace's owners and administrators.
Space settings, Configuration, "Move from Discord or Slack".
The copy needs no Slack app, no sign-in at Slack and no token, and nothing changes at Slack ([decision 0163](decisions/0163-moving-from-slack.md)).

## What Slack puts into the file

Read at Slack's own pages on 2026-12-25.

| Plan | What the owner can export |
|---|---|
| Free | public channels of the last year, with links to the files of the last 90 days |
| Pro | public channels, with links to files |
| Business+, Enterprise | the same; private channels and direct messages too, once Slack approved a full export |

- [Export your workspace data](https://slack.com/help/articles/201658943-Export-your-workspace-data) has the steps and the plans.
- [How to read Slack data exports](https://slack.com/help/articles/220556107-How-to-read-Slack-data-exports) has the contents.
- The file holds links to files, not the files. A link carries its own key, so whoever has the .zip can open them. Slack does not say how long a key works, and a link ends with its file, its channel or the workspace.
- Custom emoji, user groups and the name of the workspace are not in it. The name is read off the name of the .zip.
- slim-m reads the JSON export, not the TXT one an Enterprise organization can get for a single member.

## What comes over

| At Slack | Here |
|---|---|
| public channel, topic | channel with its topic |
| archived channel | channel nobody can write in, in the category "Archived" |
| private channel (full export) | channel that only its members and the administrators of the Space see |
| person | placeholder with name and picture, `name@slack`, until they claim it |
| message, time, edit | the same; an edited message shows its last text |
| bold, italic, strike, code, quotes, lists, links, entities, rich text blocks | the same in slim-m's format |
| mention of a person or channel | a real mention, which tells nobody |
| thread, "also sent to channel" | thread; the reply stands in both places |
| reaction | how many reacted, with skin tones; one of the Space's own emoji when it has the same name |
| pin | pin |
| file, picture | attachment, fetched from Slack in the background |
| message of an app or bot | plain message under the app's name |

Notices, unread marks and push stay quiet, as with a copy from Discord. Search finds everything.

## What does not, and why

| Left out | Why |
|---|---|
| direct and group messages, even in a full export | the people in them never agreed to hand them to the owner of a Space; the screen says so and the report counts them |
| lines by Slack itself, such as who joined | they say nothing about the conversation; counted |
| deleted messages and earlier versions, where a workspace keeps them | whoever deleted them wanted them gone; counted |
| files whose link is missing or dead | Slack has no more to give; each dead link is tried once, the message names the file and the report lists it |
| pictures of custom emoji | not in the export; add them here under the same name first, and reactions use them |
| user groups | not in the export; a mention stays as text |
| canvases, lists, workflows, apps, reminders | no counterpart here |
| email addresses, phone numbers and profile fields | never read into the database |
| who reacted | the numbers are kept, the names are not, as with a copy from Discord |

A message above 1 MiB and a day that is not valid JSON are skipped and counted, and the rest goes on.

## People

Each person gets a placeholder that cannot sign in.
There are two ways to become the author of one's old messages, as after a copy from Discord:

1. "This was me", on the card of the copied person or under Settings, Connections. The request waits until an administrator answers it, whenever they have time ([decision 0165](decisions/0165-this-was-me.md)).
2. A claim code, the last resort: an administrator hands it out from the person's card.

While names are switched off, the placeholders show as "Slack member" without a picture.

## How it works

- The app sends the .zip in parts, `POST /slack-import` and then `PUT /slack-import/file?offset=N`. The length of the file on disk is what has arrived, so a lost connection, a restarted app or a killed server goes on from there.
- The parts go straight to disk. Size, limit and free room (seven times the file, for it and its index) are checked before the first one, and the limit at every one.
- `crates/slimm-slack-reader` reads the .zip once, front to back, into an index: an SQLite file of its own next to it. Then the .zip is deleted. Files are never unpacked under the names the .zip gives them, so a name with `../` in it is only a name.
- The index implements `Source`, which the copy from Discord reads from as well. Pause, resume, report, claiming, removal and progress are the same code; `Origin` keeps the two apart in words and `is_live` in behaviour, as nothing new can arrive from a file.
- The key in a link stays in the index. The database, its backups and the messages hold addresses without it. A newer export brings a file that could not be fetched, if its link works again.
- A thread is named after the first words of its message, without the people in them. Private channels have no name there or in topics.
- When two channels have the same name, the folder of that name is read for the private one only.
- The index goes when the copy is over, stopped or cancelled. A copy nobody starts is thrown away after 7 days.

### Numbers

The copy needs numbers in the order of time, Slack has texts.
A message's number is made from its `ts`: the milliseconds in the scheme Discord uses, then its place among the messages of that millisecond.
People, channels and files get a hash of their id in a range of their own.
The same file twice gives the same numbers, which is what makes a second import add nothing.
Discord's scheme starts in 2015; earlier times run backwards from there as negative numbers, and compare as signed.

### Limits against a hostile file

| What | Limit |
|---|---|
| file | `SLIMM_SLACK_IMPORT_MAX_BYTES`, 8 GiB |
| unpacked | 50 times the file, or 1 GiB if that is more; one entry 4 GiB and 300 times its packed size above 16 MiB |
| entries | 5 million |
| people, channels | 300,000 and 100,000 |
| one message, one channel's own record | 1 MiB, 8 MiB |

JSON is read as a stream, one message at a time, so none of these is ever in memory as a whole.
Of channels and people only the few fields that are needed stay in memory, each cut to a length no real one has.
Links are fetched from `files.slack.com` and `avatars.slack-edge.com` over HTTPS only, and a redirect to anywhere is not followed.

### Time and memory

Measured on 2026-12-26 on a desktop with a release build capped at 512 MB, with made-up exports.

| Export | Copied in | Memory at most |
|---|---|---|
| 100,000 messages | 33 seconds | 109 MB |
| 1,000,000 messages in 100,040 channels and threads, 50,000 files | 5 and a half minutes | 281 MB |

Threads cost more than messages: each is a channel of its own.
Taking a copy with 10,000 threads and 100,000 messages out again takes about 35 seconds, in the background. A message somebody else writes meanwhile waits 15 ms as a rule and 134 ms at most.

### Switching it off

`SLIMM_SLACK_IMPORT=off` closes both addresses, and the app does not ask where a Space comes from.

Slack is a trademark of Slack Technologies, LLC. slim-m is not affiliated with it.
