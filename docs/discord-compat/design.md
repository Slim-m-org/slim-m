<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Move my server: how it is built

A Discord server's owner adds a bot, the server copies the community over, and the community's bots connect here with the address changed.
This file fixes the points that every part relies on.
Points marked "owner" are built under the recommended answer and stay switchable until the owner decides.

## Where things live

- `crates/slimm-discord`: ids, wire objects, permission and text translation, and limits. No database, no network, so it builds and tests in seconds.
- `crates/slimm-server/src/discord/`: everything that needs the store and the hub. `rest/` (the bot API), `gateway/` (live events), `import/`, `voice/`.
- It runs inside the one server process. Nothing extra to install for a self-hoster.
- Nothing of it is made or running before a Space has a bot, a webhook or a copy ([decision 0160](../decisions/0160-the-compatible-api-is-made-on-first-use.md)).
- The native bot API does not change for bots that use it.

## Address

- REST answers at `/api` and `/api/v6` to `/api/v10` (older libraries still ask for 8), all alike, the gateway at `/gateway`, files under `/cdn`. For a bot, the Space's address takes the place of `https://discord.com`.
- The bot token is the slim-m bot token (`Authorization: Bot <token>`), in either of two shapes.
  Some bots read their number out of the token and some libraries check its length, so the same secret also comes as `base64(number).6.38`, the shape of a Discord token.
  It is shown beside the other when a token is made (`discord_token`), nothing more is stored for it, and it works at the Discord addresses only.
  The number in it is public; a right secret under a wrong number is refused.
- A bot needs an address setting or a one-line change to use it, because most libraries hold Discord's address themselves.
  No tool that does this from outside is shipped.

## Only the server's owner can start a copy

- The owner's rule of 2026-12-22: nobody but the owner of the Discord server may copy it, not even an administrator.
- The Space shows a one-time code. The owner runs the bot's `/move start` command in their Discord server with that code, sees which Space address will receive what, and presses the button to agree.
- The command and the button are checked against the server's current `owner_id`, read fresh from Discord, never against a role or permission. Anyone else gets a private refusal, and nothing is read before the owner agreed.
- An agreement covers one server and one Space, and the code runs out after 15 minutes. It ends when the owner runs `/move stop`, the bot is removed or the server changes hands. A stop is written down before the owner hears of it, also while the copy waits to begin, rests or cannot reach Discord, and an answer that says otherwise asks to try again. The walk checks it before every start and on every gateway event that touches it.
- The same rule holds when somebody uses a bot of their own.
- It governs this bot. Discord itself lets administrators read their server with other tools.
- In the Space, all of it is for the Space's owner alone (`require_owner`): looking, beginning, starting, pausing, cancelling, answering and taking a copy out. Handing out a claim code and removing one person's words stay with every administrator.

## Who can read a copied channel

- `crates/slimm-discord/src/reach.rs` works out who reads a channel on Discord from the rights of the whole server and the rules of the channel together. Comparing only rules is wrong, because many servers close everything to everyone without a word in any channel.
- `rules_for_readers` writes that set as rules a Space understands, and `discord_channels.readers` keeps it. A later copy compares the kept set with today's (`closed.rs`, `openness.rs`).
- `openness_table.rs` runs through the combinations and expects that nobody reads more here than there.

## Whose bot reads

- Today the owner uses a bot of their own.
- A public bot is planned: one bot that people add, instead of creating their own in the developer portal. Its name is told by the server that uses it and stands in no text of the app.
- Its token must never reach a Space that somebody else runs. So the reading side is a part of its own that can run away from the Space and hands over pages and events through one interface; with a bot of their own, a Space runs that same part itself.
- Discord counts limits per bot, 50 requests a second over all servers, so the reading side shares them fairly between moves that run at once.
- Where the public reading side runs, and that it stores nothing, is an open point for the owner.

## Ids

- One rule, `slimm_discord::ids`: snowflake = the UUID's millisecond and its low 22 bits.
- An imported object is stored under a UUID built around its Discord id, so channel, role, user and message ids that a bot has saved keep working, and importing twice finds the same rows.
- A snowflake is looked up by its kind and an index range over one millisecond, then compared. No table with a row per message.
- `discord_id_overrides (kind, snowflake, id)` holds the exceptions and wins over the rule: a person who claimed their Discord account, an id outside Discord's time range, and the second of two objects of one kind that would share a number.
- Every row whose id a client may choose is settled by `settle_number`, or by `settle_numbers` for a page of an import, inside the transaction that stores it: when its number is taken, it gets one of its own.
  Channels, categories and roles from before that are settled by `settle_old_discord_numbers` when the server starts, and of two that share a number the older one keeps it.
  Channels and messages are held against each other too, because a thread is found by the number of its message.
  `tests/it_infra/numbered_tables_gate.rs` names those tables, and a new table with a Discord number fails there until it is listed.
- A number that was given stays, also after a message is deleted, because its row stays too.
  Deleting an account is the exception: the stored number says who the person is on Discord, so it goes with them.
  Nobody else can come by it, because the server makes the ids of people.
  The running server forgets it within six hours.
- Two numbers can change: the Space's own at the first copy (and at the first of another server once that copy was removed), and a person's when they claim their Discord account.
  `pass_discord_number(conn, number, copy, to)` hands a copied account's number to the member inside the claim's transaction, also when somebody else had claimed that copy before; that person goes by their own id again.
  Until the copy's messages have moved, the copy goes by the member's number too; `account_behind` in `store/discord/ids.rs` is where the import says who claimed whom.
  After the commit `discord_renumbered` has to be called: it forgets the remembered numbers and has the bots' sessions start anew.
  For the Space's number that happens at once, for people ten minutes after the first claim, so that a hundred claims are one restart, and spread over two minutes more, so that not every bot starts in one moment; new messages carry the new number right away.
  Such a restart does not count towards a bot's 1000 a day.
  A member can begin to link their account six times, and then once in ten minutes, because every claim is such a restart.
- A thread goes by its own stored number if it has one, and otherwise by that of its first message.
- The everyone role has the Space's own number, and a thread has the number of the message it hangs off, as on Discord.

## Order

- `seq` stays the only order of a channel. An imported channel starts its counter at 2^40.
- New messages take numbers upwards from there. History is read from newest to oldest and takes numbers downwards, so both can run at once and nothing already placed ever moves.
- 2^40 is safe for JavaScript numbers and leaves a trillion places below.
- A page of history, its place in the walk and its checkpoint are written in one transaction. A stop at any point resumes from the checkpoint.
- Within a channel `created_at` rises with `seq`, or stays equal, and the import has to keep it so, whichever way it walks: a message takes a place in `seq` that fits its Discord time.
  What was said on Discord while the copy ran and arrives late is stored with the time of the message before it, not with an earlier one.
  `before=`, `after=` and `around=` take a number, which is a time, and turn it into a place in `seq`; a message out of step would be skipped or read twice.

### Why old messages do not go into a channel that is already there

Decided by the owner on 2026-12-26: the import is offered only while a Space is new.

- A channel made here counts from 1, so older messages would need numbers below zero; nothing that was said here may change its number.
- The server could hold them: `seq` has no lower limit, and `/sync` and the unread marks only look above zero.
- Installed apps take them in but never show them, because 0 means "not sent yet" and only numbers above it are shown.
  A jump to such a message stops at the wrong place, and paging up ends at the first message said here.
- So the server would have to leave them out of `GET /channels/{id}/messages` until an app says it understands them, and members would see the old messages only after an update.
- Time would also run backwards once, where the old messages end and those said here begin.

## People who are not here (owner)

- Recommended and built: each Discord author becomes an account that cannot sign in, marked as imported. It shows their name and picture with a "from Discord" badge and is left out of the member list, mentions and counts.
- Linking the Discord account claims it: the messages move to the real account and the badge goes away.
- A deletion request removes that person's imported words like any member's account deletion, and keeps a block so a later import does not bring them back.
- Somebody who cannot link their account gets a one-time code from an administrator (decided by the owner on 2026-12-22, `store/discord_import/claim_codes.rs`). It needs the administrator's password and a rank above every role it gives, lasts three days, is stored as a hash, and dies with the copied account. The view `discord_people` says who is who, by a link or by a code, and everything in the importer asks it.
- Who may take over a copied account is one rule for a link, the sign-in portal, a code, a request and a copy (migration `0426_claim_rules.sql`, `store/discord_import/claim_rules.rs`).
  Nobody new becomes a person who is banned on Discord, or whose copied account, or a member who was or linked that person, is banned or kicked here.
  A trial account becomes nobody, because the sweep would remove it with its history.
  A link is saved all the same, and the claim happens when the account is kept, the member is let back in or signs in after a kick, or at the next link.
  Somebody who already is that person stays that person, and a trial account that holds copied history is not swept.
  Removing a trial or removed account that never became the person leaves their copied history alone: its link does not erase them.
  Whoever deletes their own account erases whom they linked, as any member does.
  A ban stands when the banned account is deleted or swept, and when the copy is taken out again, until it is lifted.
  A kick does not outlive the account it was aimed at once that account is deleted or swept.
- What moves to a member needs the link or the code to be there. After an unlink, `account_behind` and the move of messages stop, and new words from Discord go to a copied account again.

## Slash commands (owner)

- Decision 0031 keeps commands as plain text. A Discord bot expects a structured call that names the caller.
- Recommended and built: only a command registered through the Discord-compatible API sends that call, only to the bot that owns it, when a person runs it. Buttons already tell a bot who pressed them (decision 0037). Native commands stay as they are.

- A command belongs to the bot that registered it. Two bots may use one name; `/name@bot` says which, and the composer offers the second one that way.
- Discord's own counts hold: 100 typed commands and 15 of each menu kind, once for the Space and once for everywhere.
- What a client sends and shows for a command is in [client-commands.md](client-commands.md).

## Rules of the bot API

- One path: a call is translated and sent through the native router in the same process. Permission checks, rate limits, the audit log and live events are therefore the native ones, and a bot sees nothing here that it would not see there.
  There is one exception: a channel carries its permission overwrites for every bot that sees the channel, as on Discord, because libraries compute permissions from them. The native API shows them only to those who may manage them.
- A channel the bot cannot see and a channel that never was are the same answer (403, code 50001).
- The permissions of a member, on interactions, members and channels, are computed from the roles and overwrites of the moment. Bits that have no counterpart here follow the nearest one that has.
- The rate limit headers show the native budget that will be charged. A 429 carries `Via`, without which discord.py takes it for a ban by a proxy.
- A call that takes several native steps is charged once, before the first, and the steps run on `lookup()`. A library repeats a refused call as soon as one step can be paid for; with a charge for each, the first step would use that up every time and the call would never end.
  Replacing a member's roles is the exception: every role is charged, and a repeated call goes on where the last one stopped.
  The files of one message are charged together before the first is stored, by the number its body names.
  Where the body comes after the files, as discord.js sends it, each is charged as it arrives, and a refusal asks for a wait after which twice as many fit.
  What reads a whole list for one answer, such as who reacted or who a prune would reach, costs one call for each page of it, before the first is read.
- `@me` may arrive as `%40me`, as discord.js writes it. `rest.rs` puts that right before any route is chosen, so routes only name `@me`.
- Every embed that goes out says `"type": "rich"` (JDA). Empty objects inside an embed count as absent.
  A field name or value that is empty or holds nothing but invisible characters is a spacer, not a mistake; an absent one is refused.
- Values may come in another JSON type than their field, because Discord takes them: a whole number or a boolean for text, `"5"` for a number, `"true"` or `1` for a boolean.
  The type of a command follows that rule, and the type of an option or of a component does not: there text is refused, with the field named.
  JDA, for one, sends the places of a command as `["0"]`.
- A call that is refused before its body was read is answered once up to 1 MiB of the rest has arrived (`rest/leftover.rs`).
  A connection that closes under an upload hides the reason: discord.py sees only that it could not send.
- A link button may lead to `http`, `https` or `discord`, as there. The app opens only what a native link button may hold; any other becomes a greyed-out button, and the bot reads its address back.
- READY carries `private_channels` and `relationships` (Discord.Net).
- As on Discord, a bot that speaks version 10 without the message content intent gets no text of messages that neither mention it nor are its own.
- An empty answer (204) has the type `text/html; charset=utf-8`, as there.
- **The answer after its event.** On Discord the event of what a bot does is nearly always there before the answer, and programs that keep their lists from events count on it.
  A call that makes or deletes a channel, thread, message or role therefore ends with `Caller::after_its_event`: every session of that bot writes what was published so far to its connection and says so.
  The wait ends after 100 ms at the latest, and a bot without a connection has none. Nor has a call that finds a session with many orders waiting. By then everything is stored, so no lock and no database connection is held. Calls with the token of a webhook or an interaction, and those of people, never wait.
  A deleted channel is taken out of the list the sessions share instead of having every channel read again (`gateway/shared.rs`).
- The server sends no WebSocket pings, as Discord sends none: a library with a reader of its own may not know what one is.
  A connection from which no frame came for the liveness deadline (90 seconds) is closed with 4009, and a bot's heartbeats, asked for every 41 seconds, keep it and the proxies in between awake.
- `encoding=etf` gives the terms of Erlang in place of JSON, which Eris, dysnomia and nyxx ask for (`slimm_discord::etf`).
  Frames are kept as JSON and turned into terms as they go out, so a bot may come back in the other encoding.
  As measured on Discord, ids go out as numbers, chosen by the key above them and never by the look of a text, and the names of fields as atoms in the old form, the only one erlpack reads.
  What a bot sends has the limit of a JSON frame before and after it is decoded and may be 32 deep; anything Discord does not take (atoms as keys, unknown atoms, packed terms) closes with 4002.
- What Discord has and the native message has not (a green button, the emoji of a control, the text as it was sent) is kept beside the message, so a bot reads back what it wrote.
- A file's address is signed for the bot it was given to and works until the end of the next day, so for one to two days.
  A bot that needs the file later reads the message again, as on Discord.
- A bot may start 1000 sessions a day and 8 at once, the next 8 about four seconds later, and hold 32, so that a new copy of a large bot can start before the old one stops.
  discord.js opens the sockets of all its shards together and lets most of them wait, so 48 unidentified bot connections per address are allowed, counted apart from the app's own.
  `/gateway/bot` announces the same numbers.
  The whole member list needs the members intent and is sent once in 30 seconds; without the intent nothing is sent at all, as on Discord.
- What the live sessions keep for bots that are slow or away is limited to 128 MiB for all and 32 MiB for one bot.
  When it runs out, the bot that holds most loses its oldest events and has to start a new session; the others notice nothing.
- A command, a press or a form is refused when the bot has no session here, and otherwise it arrives.
  A session that can still be resumed counts, for the two minutes it may be: the bot gets the command when it comes back.
  A bot whose process died identifies instead, and its new session is handed what the old one still had: every command, press and form it neither answered nor confirmed by a heartbeat or a RESUME, in that session or another, for as long as its token works (15 minutes).
  Each is handed on once only, because it may be what the bot died of.
  They are kept in memory only: a restart of the server drops them, and so does the bot leaving.
  A bot can therefore get one twice when it dies between getting it and answering it; Discord would have lost it.
  A bot that says goodbye (close code 1000 or 1001) ends its session at once.
- Answers to an interaction are not among the bot's 50 calls a second, as on Discord; each interaction has a limit of its own.
- A bot may start 20 new private conversations at once and then one every five seconds (`Class::BotNewDm`), over either API, because each shows up with somebody at once. Those that exist are not counted.
- A request is signed in long before it writes. Whatever a removal takes from somebody (emoji of a bot, webhooks, invites, places in private threads) is therefore kept only if its author is still here, asked in the transaction that writes it (`must_be_here`).
- An event is read and translated once for all bots that hear of it.
  What depends on the reader is put in for each: the signed file addresses, whether it is mentioned, its own reactions and votes, and which channels it sees.
- A read that goes past the native routes to the store is listed with what checked it in `tests/it_infra/compat_reads_gate.rs`, and a new one fails there until it is.
- `/gateway/bot` is not enough for discord.py, which opens `gateway.discord.gg` by itself. That name has to be changed to the Space's address too.
- **A bot is in the Space from the moment it is made**, before it first connects, so it never sees the server arrive while it runs.
  Some set a server up only then. `POST /bots/{botId}/announce` tells its open connections that it left and, a second later, that it joined, on a person's click with Manage Server and never by itself; nothing changes in the Space.
- **A bot with Move Members moves whoever is in a call, however high they stand, the owner included** (decided 2026-12-23 without the owner of slim-m, open for them to overrule).
  Bots that make a room for whoever joins a channel need it, and the first to try one is usually the owner.
  The person has to be allowed into the other channel, and the bot has to see both and hold the right in both.
  Putting somebody out of a call, muting and deafening still need the higher rank, and so does a move over the native API.
  The moderation history names the bot, the person and both channels.
- Changes to bots' emoji are told of at once and then every ten seconds at most, because a bot puts up hundreds one by one when it first starts and every app reads the whole list each time.

## Webhooks (owner)

Decision 0030 gives a webhook an address that posts text and embeds and does nothing else.
Discord's also reads, changes and deletes what it posted, sends files, and shows its token to its maker again and again.
Popular bots rest on that, so there are two kinds now:

- A webhook a **person** made stays as 0030 has it. Its address works in Discord's form too and only posts.
- A webhook a **bot** made through the Discord-compatible API posts as that bot, under the bot's own permissions, with the name it was given or the name of the single message. People see that name beside the Bot badge.
  Its token also reads, changes and deletes the messages posted through this webhook, in its channel and the threads the bot sees there, and nothing else.
  When the bot loses a permission, is removed or its token is revoked, its webhooks lose the same.
  Posting takes what the bot needs to post there itself. Renaming and deleting take Manage Server or the approved Manage Webhooks (see "Rights kept beside a bot"), and stop once neither is held.
  That holds at both addresses, Discord's and the app's own, and also after the webhook was given a new one: the row says that it was made for a bot (`webhooks.is_for_bot`).
  A webhook that a bot makes with the app's own API has no such mark and goes on as 0030 has it.
- The token is not stored. It is made from the server's key, the webhook and the bot, so it can be shown to the bot again.
  Nobody else is shown it: another bot that may manage webhooks reads the webhook without a token.
  When an administrator gives the webhook a new address, that one is random, and the bot no longer has it.
- A wrong number and a wrong token are the same answer (404, code 10015) and count towards the limit of failed sign-ins. An address that is over that limit is refused before anything is looked up.
  The same holds for bot tokens, except for one that was good within the last hour, so the calls of a bot go on working beside another one with a bad token.
  That is for calls only: connecting to the gateway has limits of its own for each address, and a bot that starts just then waits as long as the refusal says.
- What is sent through a webhook is charged to that webhook and not to its bot, so whoever holds one address cannot use up what the bot itself may do.
  All webhooks of one bot together may do three times what one may.
  In a channel with slow mode their messages count as the bot's, since the bot is their author.

A webhook has a picture and a post through it may bring another (`avatar_url`), always with the bot label beside it; see the last addendum of 0030.
An outside one is loaded by the server like an embed's picture, and an address of an avatar here is shown from here.
Bots read `avatar` for the webhook's own picture only: for one from outside it is null, because there is no file here that a hash could name.

## Emoji, polls and sounds

- Texts and reactions hold a custom emoji by its name. Giving it another name takes its reactions along; text stays as it was written, and the old name in it shows as text.
  An emoji may have millions of reactions and SQLite has one writer, so they move in steps of 500, the newest messages first, with room for others between them (`store/reaction_moves.rs`).
  Until its turn comes, a message shows such a reaction as the old name in text. The old name is refused as taken until all have moved, and a restart goes on where it stopped.
  What a deleted emoji of the new name left behind is dropped first, so nobody's old reaction turns into another picture. Deleting an emoji touches no reaction.
- `emoji.changed` tells every connection that the set changed, and names nothing. The app reads the list again, and a bot is given the whole list, as on Discord.
- **An application's emoji** belong to its bot and need no right, as on Discord (decided by the project lead for now, 2026-12-23, open for the owner to change).
  They are rows of the same table with a `bot_id` (migration 0350), because whoever reads a message finds an emoji by the name in the text. That name is made by the server, `blob_z` and ten hex digits of the id, so a person's `:blob:` never turns into the bot's picture and a Space emoji may have the same name. The bot sees only its own name for it.
  The Space's emoji never get a name of that kind, because old messages keep the name when the bot is gone and would then show another picture.
  The number of one (`<:blob:id>`) works for its bot alone, and nobody else starts a reaction or stamps a screen with it, over either API. On a message that has such a reaction everybody may join in.
  Text is not checked: a person or another bot that writes the whole made-up name shows the picture, which does no harm.
  The list of emoji (`GET /emoji`) marks them with `bot`, for the app to draw them and to offer them to nobody; apps released before that show them in the picker.
  One bot keeps 300 and all bots 1000 together; the Space's own emoji have no limit unless an admin sets one. Who may manage emoji may delete them too. They go when the bot leaves or is removed, pictures included; turning a bot off keeps them.
- Who voted for what in a poll is told to nobody but the voter, and bots are no exception: no list of voters, no vote events. For the owner to decide: whether a bot may see the votes in a poll it asked itself, if the poll says so to those who vote.
- A poll has two to ten answers and one or several votes for each person, as on Discord. More than ten answers are refused at their field rather than cut down, because people would then answer another question than the bot asked.
  Votes stay secret: a bot is told totals and its own vote, also of the poll it made, and the list of voters is refused.
- Ending a poll early is up to its author alone, in the app's API too.
- Sounds are the clips of the soundboard, with its limits. Stickers are not planned.
- The number of a deleted webhook is remembered (`retired_webhooks`), since its messages and the audit log go on naming it.

## Kicking (decided by the owner, 2026-12-22)

- Kick Members also removes people, as on Discord. There is no separate permission for it, and roles that already held it gained this with the update.
- Deleting what the person wrote needs Ban Members as well, for a kick too.
- A kick ends the person's sessions and takes their roles. Their invites, their bots and their webhooks go on working, and they come back by signing in.

## Private threads

- A private thread is a channel with `private_under`, the channel it belongs to (migration 0331).
  It has no overwrites and takes none.
- Whoever is in it, or manages channels in that channel, has there exactly what they have in that channel, less what a lock takes. Everybody else has nothing.
  So nobody gains a right through one, somebody who loses sight of the channel loses the thread, and nobody can be added who does not see the channel.
- A trigger deletes it together with that channel. A kick ends the membership; somebody who comes back is not in it.
- One function decides (`store/private_threads.rs`, `narrowed`), and every way of working out rights calls it. `tests/it_chat/private_threads.rs` compares them.

- A thread stands where its channel stands: it takes the channel's category and position, and is moved, reordered and purged (message retention) with it. It has no retention of its own.
- It has no notification settings of its own either. Muting the channel mutes it, and a message wakes its members and whoever is mentioned, not everybody who could look in.
- A message lets in those it may ping, once it is stored: 25 people for one message, 1000 in one thread.
- A ban ends the membership, as a kick does.

**What starting one takes.** Decided by the project lead for now (2026-12-23), open for the owner to change.

- A bot needs Send Messages in the channel, and to see it. People need Manage Channels and Manage Roles there as well, as before, until the app has a place for private threads.
  The rule is one function, `needed` in `http/private_threads.rs`, and a test there holds the `Create Private Threads` that bots are shown to it.
- The stricter rule guarded against a room that hides from those who run the server, or gives somebody more than they had. Neither can happen: whoever manages channels there always sees every thread, and a thread gives nobody a right they lack in its channel.
- What is left is noise, which is bounded: 250 open threads for one account, 500 in a channel, 2000 in the server, and 20 started at once and then ten a minute (`Class::PrivateThread`).
- Only open ones count, as on Discord. One that is locked or put away gives its place back, and needs one again to be opened (`store/private_thread_room.rs`). A message opens one that was put away: a bot's is refused when there is no place, a person's goes through and counts.
- All of them together, closed ones too, are at most 5000, which Discord does not have. Each is judged for everybody who lists the channels: with 5000 the list took 61 ms for a member and 161 ms for a manager, who is sent 2 MB (development build on a busy machine; 1 ms without any). One account has at most 2500 of them, so that one busy bot leaves places for others. Whoever reaches either bound is told to delete some.
  A copied server fills the Space to 4000 at most, so that 1000 stay free, and is not held up by the bounds for open ones (`mapping.md`, Private threads).
  Open: a busy ticket server reaches 5000 in a year or two. The way out is to leave the private threads that were put away out of the channel list and load them on demand, as Discord does with archived threads. The list then costs only what the open ones cost: with 2000 it took 25 ms for a member and 68 ms for a manager.
- Whoever started one may name it, put it away, take it out again and delete it for as long as they can write in it. Deleting is more than Discord allows a maker; a ticket bot without a large right needs it to stay below the bounds. Locking stays with those who manage it, and a locked one is neither taken out nor deleted by its maker.
- All that one request changes of a thread is stored at once (`Store::edit_thread`), or nothing when it would open the thread again and there is no place. Whether a bot's message may open one is asked inside the insert of the message, whatever kind it is.
- The admin log names the account, the channel and the thread.

## Two at once

- **An overwrite is judged in the turn that stores it** (`Store::turn`, `turn_to_judge`). The turn is the one write lock of the database, taken before the caller's rights, the ranks and the old row are read, so nobody changes them in between. Whoever holds it must start no other write.
  The holder judges through four connections kept for it (`Turn::store`), which cannot write: plain writes wait for the turn while they hold a connection of the others, and a few of them would leave the holder none.
- **News of a channel leaves in the order the changes were stored** (`Hub::channel_news`). It carries the whole channel, its place too, so an older one told last would stay on the screen until the list is loaded again.

## Rights that differ

Decided by the project lead for now (2026-12-23), each open for the owner to change.
They hold for bots over this API alone; people, and the same bot over the app's own API, meet the rules of the app.
The checks are in `http/discord_rights.rs`.

- **An overwrite that only gives needs no rank.** A ticket bot lets in whoever asked for help, and that may be the owner.
  So a bot may write an overwrite on a person above it if none that denies something stands there, it denies nothing, keeps every right the person's overwrite there allowed before, and gives only what the bot holds in that channel.
  Denying, lifting what somebody denied, dropping a right and deleting the overwrite stay refused, and so do roles above the bot and the overwrites of a category.
- **Emoji have a budget of their own**: 15 at once and then 30 a minute for one bot (`Class::BotEmoji`), where other uploads get 10 and then three a minute. Bots put up their whole set when they start. The limits on size and number are the app's.
  Those of the bot's own application go faster, 15 at once and then 5 a second (`Class::BotOwnEmoji`), and at most 600 in any hour (`Class::BotOwnEmojiHourly`: 300 at once and 300 more over an hour). An upload refused for its name costs nothing of the hour, because no picture is checked.
- **A new channel leaves out overwrites on nobody.** When the number is no role's and no person's, the row is dropped and the channel is made, as measured on Discord. Changing a channel still names it as unknown.
  A row that gives a role's number for a person's, or the other way round, is refused, since dropping it could leave the channel open to somebody.

## Rights kept beside a bot

Decided by the project lead for now (2026-12-23), open for the owner to change.

Discord has a right for webhooks and one for threads; here the first is part of Manage Server and the second of Manage Channels.
Giving a bot one of those large rights so that it can lock a thread would give it far more than it asked for.
So Manage Webhooks (bit 29) and Manage Threads (bit 34) are kept beside the bot, in `discord_bot_rights`, in Discord's own bits.

- **Who approves them:** the person who adds the bot or edits it, which takes Manage Server. `POST /bots` and `PATCH /bots/{botId}/permissions` take them as `discord_rights`, a list of `manage_webhooks` and `manage_threads`; leaving the field out of the second changes nothing, and an empty list takes both away. They are empty unless a person sets them; the server and the bot itself never do.
  Nobody gives what they lack: `manage_webhooks` takes Manage Server and `manage_threads` takes Manage Channels, as the rights that cover them here. What the bot has already may stay when somebody else edits it; that is judged at the write, so a right taken away meanwhile does not come back. A new token hands over all the bot has, so whoever asks for one needs the cover of each right too. Taking one away takes only Manage Server, and counts at once, on open connections too. The moderation log names each change.
- **How long:** a new token keeps them. Turning the bot off and removing it from the server drop them, so whoever brings it back is asked again. A bot that was added without them has none until somebody adds them in its settings.
- **What they allow** is in `http/discord_rights.rs` and `store/discord/rights.rs`, and only this API asks there. The app's own API goes by the bot's roles.
  Manage Webhooks makes, lists, renames and deletes webhooks in the channels the bot sees; it is never shown the token of one it did not make.
  Manage Threads names, locks, puts away and deletes public threads, and takes people out of them. A name or an archiving of a thread that is not the bot's own is in the admin log as `channel.thread_edit`; locking and deleting have their own lines. A private thread stays out of sight without membership or Manage Channels, and managing it takes Manage Channels as well.
- **They add and take nothing away.** Through this API a bot manages webhooks with the approved right or with Manage Server, and threads with the approved right or with Manage Channels there, for with those it could do the same over the app's own API. An administrator has both. What the server never does is write a right into `discord_rights` because a role is large.
- **What a bot is shown is what it may do.** Libraries work rights out from roles and overwrites, so the bot's own role shows the approved bits beside those its rights cover (the role all bots share, when it has none of its own).
- **A locked thread** is open to a bot that manages threads, also one it locked itself. This is worked out where every right is (`store/permissions.rs`), so it holds over the app's own API as well: the one thing there these rights count for. People, private threads and bots without the right are not touched by it.
- **In one channel** an overwrite cannot hold these bits, for the app has no such rights to store. Two things follow.
  Denying the bot Manage Channels in a channel denies it that channel's threads too, and allowing it gives them, as the overwrite shows.
  Manage Webhooks cannot be denied in one channel other than by hiding the channel. A bot that writes either bit alone into an overwrite reads it back without.

## The sync

A copied Space can be kept in step with the Discord server it came from, for as long as its people are on both.
Everything of Discord comes here by itself; what is said here stays here, except an answer that its author sends to Discord.
The code is in `src/discord/link/` and `src/store/discord_link/`, its migrations are 0520 to 0523.
[link.md](link.md) is for whoever runs a Space with it.

### What the owner decided

- 2026-12-22: the one-time copy does not depend on this, and a Space that never turns it on behaves and costs as if the code were not there.
  No task runs, no connection to Discord is open, and the triggers stop at their first look into an empty table.
- 2026-12-30: the Space is kept up to date live with everything said on Discord.
  Somebody who is pinged there can answer from here, and the answer goes through Discord.
  Nothing else that is said here goes there: "not spam every message I send in slim back to the discord".

### Modes

A channel has one of five modes. `replies` is the default everywhere.

| Mode | From Discord | To Discord |
|---|---|---|
| `replies` | everything | answers that their author sends there, and the edits and the delete of those |
| `in` | everything | nothing |
| `off` | nothing | nothing |
| `both`, `out` | everything, nothing | everything |

The engine can carry everything in both directions, because it was built for that first.
`both` and `out` are refused by the API; only a setting of the reader that tests use (`carries_all`) lets them through.
So nothing in the app or the schema's descriptions promises them, and whoever wants them later finds them tested.

### Who allows it

- It runs with the bot of the Space's owner or the one of whoever hosts the Space, never a user token, and never reads or writes a private message.
- One Space has one sync at a time, with a server it was copied from.
- It has an agreement of its own, because a copy reads once and this goes on.
  The owner of the Discord server types a code (or agrees on the host's page), and the question says that the Space goes on reading and that members can send answers.
- The owner of the Space begins it, every administrator can pause and stop it, and it begins by itself once the owner on Discord said yes.
- With an own bot, Discord is asked who owns the server before every start, every minute, and on every event that names an owner.
  `/move stop`, a removed bot, a new owner or a refused token end the sync at once.
- The token stays sealed for as long as the sync lives and is deleted with it.

### How a change comes from Discord

One gateway session, whose events are applied in the order they came.
A copied message has the id its Discord number gives it, so applying an event twice changes nothing.
The session id and the last applied number are stored behind the applied events, never before them.
After a cut or a restart the session is resumed and Discord sends what was missed.

When Discord refuses to resume, that is a gap.
New events wait in memory while every channel is read on from its last message, oldest first, and its last hundred messages are compared for edits, deletes, reactions and pins.
Then the waiting events are applied and the sync is live.
Behind it a slow sweep reads every channel once more, a hundred messages at a time and only when nothing live waits, and applies older deletes and edits.
It goes on after a restart, and the status says how far it is.

An answer Discord gives when it is asked can be older than an event that was applied while it travelled.
So a message is asked for again when it changed meanwhile, and words with an older edit time never replace newer ones.
Reactions have no time and no number: one whose event came before the last count is counted by asking and not added.
Only the stretch between the first and the last message Discord really returned is compared.
An error, an empty page or a lost right to read is never taken for deletes.

From Discord a channel takes thirty messages at once and then five a second.
The rest waits in its order in Discord's own history, so other channels do not wait for it.

### The gap after the copy

The copy ends one day and the sync can begin many days later.
Each channel's start is fixed when the sync first starts, at the newest message Discord has then; everything between the end of the copy and that is read first, like any other gap.
It is old news, so it arrives without frames, pushes and unread marks, and at the end open clients read their channels again.
Only somebody who was pinged in that time finds the channel unread, from that message on, and gets no push for it either.

10,000 missed messages of text in five channels, half of them in one, took 58 seconds against the made-up Discord described under Speed, and longer with files.
The process grew by at most 84 MiB meanwhile, with the made-up Discord in it.

### Pings and answers from Discord

A ping of a member who linked their Discord account is a mention here, with the push they chose.
So is an answer on Discord to something they wrote, also to an answer that was sent from here: Discord knows that one only as a webhook's, and the stored pair says whose it is.
A name that only looks like a member's is no mention.
People without a linked account appear by name as in the copy.

### An answer from here

- `to_discord` on a send, together with the message it answers, asks for it. The server says yes only where that message came from Discord through the running sync and the author's linked account is on that server.
  Whether they may write in that channel there is judged when the answer goes, by their roles, timeout and ban there.
- `on_discord` on a message says that it can be answered there now, and `discord_sync` on a channel says what the channel does. Both are worked out when somebody reads, because a pause changes them for everything at once.
- `sent_to_discord` is `waiting`, `sent` or `refused` and lives in `discord_link_replies`, with the outbox row in the transaction that stores the message.
  An answer that could not go for an hour is `refused`: by then the talk there is somewhere else.
- It appears through a webhook with the author's name and picture on that server, with a quote line that links the original, because webhooks cannot answer.
- It pings the person it answers and nobody else, whatever its text says: `allowed_mentions` names that one person, and never everyone, here or a role.
  When its author switched the reply's ping off (`mention_reply`), it pings nobody there either.
- Edits and a delete of it follow. Nothing else of it does: no reaction, no pin.

### Never an echo

- A message here whose id spells a Discord number under this server's key came from Discord, so it is never sent there.
- A message there from one of our webhooks that has a pair or is the one on its way is never written here.
- Webhook addresses have no nonce. So one channel has at most one message on its way, noted before it is sent.
  When no answer came, or the process died, the channel is read again after five seconds; a newer message from our webhook without a pair, with the same name and the same words, is that message.
  It is sent again only when that lookup succeeded and found none.
- A webhook made just before a crash is found again by its name, which carries the number of the sync.
- When somebody moved one of our webhooks to another channel, the message is taken back there, the webhook is dropped, administrators are told, and the message goes out again through another one.
- A later copy leaves out everything from webhooks that were ever ours.

### Who may read

- Nothing goes to a side where more people read the channel than on the side it comes from. `readers.rs` goes through every combination of roles that can make a difference.
- Each direction is decided alone. A closed direction carries nothing except deletes. When only the way to Discord is closed the channel says `in`.
- In `replies` only the bot's right to webhooks closes the way there, because whoever sends an answer to Discord knows who reads it. When Discord refuses against its own rules, the channel says `in` for ten minutes, or until something about it changes.
- A channel that is opened later starts at its newest message of that moment. What was said before is not brought.
- Private threads never come. A channel in which somebody on Discord sees no history is open for administrators here, like its copy.
- Administrators read everything on their own side. That cannot be mirrored, and both owners are told before they agree.

### Who is who

- A person who linked their Discord account is one person: what they write there is theirs here, and an answer of theirs appears there with the name and picture they have there.
- What Discord says about people is kept by their Discord number (`discord_link_people`): roles, nickname, timeout, ban, and whether they are on the server.
  Without the Server Members switch Discord sends no such events, so somebody's entry is asked for again when it is older than thirty seconds.
- Whoever is banned or timed out on one side does not get past it through the sync, as far as it is known that both are one person.
- What was held back is not brought later, whatever the reason. `discord_link_withheld` remembers the numbers, because channels are compared again after every gap.
- People who asked to be left out stay left out.

### Changes of the server

These follow from Discord: a new channel, its name, topic and place in a category, new roles, role names, nicknames, joining and leaving.
Nothing of this goes the other way, and rights and rules never follow. When they drift apart the affected direction closes and administrators are told why.
Deleting a channel and bans of linked people follow only when the owner of the Space says so, and are off at first.

### Many deletes at once

A person's or moderator's delete on Discord always crosses, also into a channel that is switched off, when the message is here.
More than 300 of them in ten minutes stop crossing until an administrator looked, and administrators are told at once: a stolen account there must not empty a Space here.
Held deletes are set aside, so nothing else waits behind them.
Whoever looks can have them carried out or forgotten, and then the messages stay for good.
The deletes of the last ten minutes and the hold itself are in the database, written before a delete crosses, so a restart begins no new count.

### The end

- Stopping deletes our webhooks, the token, the session and what waits to go. It also works when the bot is gone, because a webhook can delete itself.
- While deletes are held back, or did not get to Discord, `DELETE /discord-link` without a choice changes nothing and answers 409 with their number, and the app asks.
- All messages stay on both sides. The pairs stay too, so that a later sync or copy knows its own messages. Edits and deletes do not cross any more.
- Taking out the copy stops the sync first.

### With the bot of the host

Whoever hosts Spaces for others can run one bot for all of them.
Its token never reaches a Space.
The Space talks to a gate (`SLIMM_MOVE_GATE_URL`) that looks like Discord and passes on what happens on that one server, and shows it a key made from its own data key.
It is the same engine with these differences, all in `link/hosted.rs` and `link/hosted_asks.rs`:

- The host's word begins, holds and ends the sync (`POST /hosted/sync`, `GET /hosted/sync` at the gate, and an event on the line). No refused request ever ends it. When an administrator lets it go on, a gate that still says `paused` is not believed for five minutes, because the host answers before its gate knows.
- The owner of the Discord server agrees on a page of the host; there is no code.
- After a gap the gate can say in which channels something was missed, and only those are read.
- A Space can sleep with an open line. Before it does, it says how far it came. The host wakes it for a ping of a linked member, and for that it knows the Discord numbers of linked members.
- An own bot has nobody who wakes the Space, so a Space with one stays awake.

### Speed

Release build, made-up Discord with Discord's limits and 90 ms for each request, 2026-12-30:

| | middle | 95 of 100 |
|---|---|---|
| Discord's event to the message here, 1 a second | 5 ms | 12 ms |
| the same, 20 a second over 48 channels | 5 ms | 11 ms |
| answer from here to there, the first in a channel (makes the webhook) | 291 ms | 299 ms |
| answer from here to there, later | 106 ms | 110 ms |
| storing a message in a Space without a sync, with the triggers and without | 139 and 133 us | 269 and 263 us |

What Discord allows was measured on a real server on 2026-12-23 and is documented nowhere: all webhooks together may post about thirty messages in a channel at once, and after that one every two seconds.
Answers alone do not come near that.

### What cannot be the same

- Editing here what was written on Discord: only its author can, there.
- Who reacted there without a linked account: they are counted, not named.
- Reactions and pins further back than a hundred messages that changed in a gap Discord would not resume.
- What happened to a channel's rights on Discord while the sync was away: when it was closed there and opened again in a gap, nobody here knew.
- What somebody wrote on Discord during a gap and who is timed out or banned by the time it is read: it stays there, because nobody says since when they are barred.
- Polls are counted on each side alone. Buttons, menus, voice, activities and events do not come.

## Voice

- Discord's voice gateway goes through this server, which checks who may be in which call. The sound goes through the voice bridge, an optional process of its own with one open UDP port, which joins the LiveKit room for the bot. End-to-end encryption is answered with version 0, which libraries accept. See [voice.md](voice.md).

## How it is checked

- Every reply and event of the bot API is validated against Discord's published description in the tests.
- Made-up servers and the bots tried while building find bugs. The score comes from a separate agent with 30 bots, one real server and recordings that the builders never see.

## Rules for this branch

- Work stays on `feat/move-my-server`. Merging and releasing is the owner's step.
