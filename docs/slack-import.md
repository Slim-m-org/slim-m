<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Moving from Slack

The owner of a Space can copy a Slack workspace into it, once, from the export file that Slack gives a workspace's owners and administrators.
"Import a server", under "Next steps" while the owner is the only person in the Space.
Space settings, Configuration shows the row once an import exists.
Older apps call it "Move from Discord or Slack" and always show the row.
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
| reaction | how many reacted, with skin tones; one of the Space's own emoji when it has the same name, `-` and `_` being the same |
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
| files whose link is missing or dead | Slack has no more to give; each dead link is tried once, the message names the file and the report counts and lists them |
| pictures of custom emoji | not in the export; add them here under the same name first, and reactions use them |
| user groups | not in the export; a mention stays as text |
| canvases, lists, workflows, apps, reminders | no counterpart here |
| email addresses, phone numbers and profile fields | never read into the database |
| who reacted | the numbers are kept, the names are not, as with a copy from Discord |

A message above 1 MiB and a day that is not valid JSON are skipped and counted, and the rest goes on.

## People

Each person gets a placeholder that cannot sign in.
There are three ways to become the author of one's old messages, as after a copy from Discord.
A new member is offered them on one page after making the account:

1. Settings, Connections, Slack, "Link", where the server offers it ([below](#linking-slack)). Nobody else has to do anything.
2. "This was me", on the card of the copied person or under Settings, Connections. The request waits until an administrator answers it, whenever they have time ([decision 0165](decisions/0165-this-was-me.md)).
3. A claim code, the last resort: an administrator hands it out from the person's card.

While names are switched off, the placeholders show as "Slack member" without a picture.

## Linking Slack

"Sign in with Slack" tells the server two ids, the person's and their workspace's, and the names of both.
No email address is asked for and no picture is kept, and Slack's token is dropped once the names are read.
The link is shown to the member alone, not on their profile ([decision 0164](decisions/0164-linking-slack.md), [decision 0169](decisions/0169-slack-names.md)).

### Setting it up

Linking is off until the owner of a server sets it up, and until then the app does not offer it.
The app also offers it only once somebody copied from Slack can still be claimed, or to unlink, because a Slack link shows on no profile.
Discord follows the same rule.
There are two ways, and the server has to be reachable at an https address for both:

- a sign-in portal that offers Slack: set `SLIMM_LINK_PORTAL` and `SLIMM_PUBLIC_ADDRESS`, and nothing is needed at Slack ([portal.md](portal.md)). Nobody runs one for others yet.
- a Slack app of your own, as below. Whoever makes the app accepts Slack's terms for it themselves. It goes before a portal.

1. Open <https://api.slack.com/apps>, "Create New App", "From scratch". Give it the name of your Space and pick your workspace.
2. Under "OAuth & Permissions", "Redirect URLs", add `https://<your server>/links/slack/callback` and save.
3. Add no scopes and no bot, and leave PKCE off. The server asks for `openid` and `profile` by itself.
4. Copy the "Client ID" and the "Client Secret" from "Basic Information" into the server's environment as `SLIMM_SLACK_CLIENT_ID` and `SLIMM_SLACK_CLIENT_SECRET`, with the address of step 2 as `SLIMM_SLACK_REDIRECT_URI`, and restart it.

An app works in the workspace it was made in.
To take people of other workspaces too, go through "Manage Distribution", "Activate Public Distribution"; an unlisted app needs no review by Slack for that.
A workspace can require that its administrators approve apps, and then one of them has to say yes once.

Slack describes all this at [Sign in with Slack](https://docs.slack.dev/authentication/sign-in-with-slack/) and [Distribution](https://docs.slack.dev/app-management/distribution).

### Whose messages a link brings

The export says for each person in `users.json` which workspace they belong to (`team_id`).
A link brings the messages of the person with the same id in the same workspace, whether the link or the copy came first.

| Case | What happens |
|---|---|
| The export has no `team_id` for somebody | "This was me" or a claim code; a link never guesses |
| Two exports name different workspaces for one id | "This was me" or a claim code |
| A guest from another workspace (Slack Connect) | works when the export states their own workspace and the app is distributed |
| Enterprise Grid, where a person has a second id for the organization | works when Slack answers with the id and workspace the export has, otherwise "This was me" or a claim code. Not tried with a real one |
| Copied by a server from before linking existed | works for people of the workspace itself; guests from another one need "This was me", a code or a new copy |
| Erased | nobody can become them |
| Banned in Slack, or banned or kicked here | nobody new becomes them; a ban or kick of this Space can be lifted, and a link made meanwhile then counts by itself |
| A trial account links | the link is saved; the claim happens when the account is kept |
| Somebody else claimed them before | what moved stays moved |

## How it works

- The app sends the .zip in parts, `POST /slack-import` and then `PUT /slack-import/file?offset=N`. The length of the file on disk is what has arrived, so a lost connection, a restarted app or a killed server goes on from there.
- The parts go straight to disk. Size, limit and free room (seven times the file, for it and its index) are checked before the first one, and the limit at every one.
- `crates/slimm-slack-reader` reads the .zip once, front to back, into an index: an SQLite file of its own next to it. Then the .zip is deleted. Files are never unpacked under the names the .zip gives them, so a name with `../` in it is only a name.
- The index implements `Source`, which the copy from Discord reads from as well. Pause, resume, report, claiming, removal and progress are the same code; `Origin` keeps the two apart in words and `is_live` in behaviour, as nothing new can arrive from a file.
- The key in a link stays in the index. The database, its backups and the messages hold addresses without it.
- A file that could not be fetched is named under its message: "notes.txt could not be copied from Slack", five names at most and then how many more. A newer export brings the file, if its link works again, and the line goes. A copy from Discord writes the same line.
  A message whose text was edited here before it ever had the line does not get one.
- The report says how many files could not be copied, then each name with its reason and how often. A link that ran out reads "The link in the export has expired. Make a new export and copy again."
- A thread is named after the first words of its message, without the people in them. Private channels have no name there or in topics.
- When two channels have the same name, the folder of that name is read for the private one only.
- The index goes when the copy is over, stopped or cancelled. A copy nobody starts is thrown away after 7 days.

### Numbers

The copy needs numbers in the order of time, Slack has texts.
A message's number is made from its `ts`: the milliseconds in the scheme Discord uses, then the microsecond within it, then a place that comes from the channel.
People, channels and files get a hash of their id in a range of their own.
The same file twice gives the same numbers, which is what makes a second import add nothing.
Two channels in 2000 pairs share a place, and of two messages of the same microsecond one then has to give way.
Which one must not depend on what else a later export holds, so the reader first hears every number earlier copies gave out (`held.rs`): what has one keeps it, and nothing else takes it.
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
