<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Where each part of a Discord server goes

What the import does with every field that Discord's REST API returns for a server.
The code is `crates/slimm-discord/src/inbound*.rs` (reading) and `crates/slimm-server/src/discord/import/` (placing).

Four answers are possible:

- **here**: slim-m has the same thing.
- **text**: slim-m has no such thing, and the words of it are kept in a message or a topic.
- **aside**: kept as Discord sent it in a side table, shown nowhere. `discord_objects` holds servers, roles, emoji, stickers and the like, `discord_channels.raw` channels, `imported_people.keep` people and `imported_message_extras` messages.
- **not kept**: says nothing that is not kept elsewhere, or must not be kept. The reason is in the table.

Everything that ends up other than on Discord is counted or named in the report of the import.
An unknown field, which Discord may add any day, lands aside.
A message that somebody deletes takes its side rows with it.

## Server

| Discord | Goes to | Notes |
| --- | --- | --- |
| `id` | here | Kept on the import, and the number of the everyone role. |
| `name`, `icon` | here | Name and picture of the Space, unless the owner of the Space turns that off. An animated icon becomes a still picture. |
| `banner` | here | The Space's banner, together with the name and picture, unless the Space has one already. An animated banner becomes a still picture. A Space that was copied before banners were gets it once after the update, without the bot. Only the first server whose name and picture were taken is asked. |
| `description`, `splash`, `discovery_splash` | aside | Only the hashes of the pictures are kept, not the pictures. |
| `owner_id` | not kept | Decides who may allow the import, and is remembered with that import alone. It gives no rights here. |
| `rules_channel_id`, `system_channel_id`, `afk_channel_id`, `afk_timeout`, `public_updates_channel_id` | aside | The administrator sets their own in the Space. |
| `default_message_notifications` | here | Only mentions: the default of every channel the copy makes. A later copy changes none that is here, and what a member chose wins. |
| `verification_level`, `explicit_content_filter`, `mfa_level`, `nsfw_level` | aside | No such setting. |
| `features`, `premium_*`, `vanity_url_code`, `preferred_locale`, every other field | aside | |
| Soundboard sounds | here | With name, emoji and volume, in the Space's soundboard. A name that is taken gets a number. They do not count towards the 48 clips people may add. |
| Scheduled events, AutoMod rules, onboarding, welcome screen | aside | Listed in the report with their number. |
| Webhooks | aside | Without token and address, which are secrets. The bot API makes its own. |
| Invites, integrations, audit log, templates, stage instances | not kept | An invite leads to Discord; the others are not read at all. |

## Channels

| Discord | Goes to | Notes |
| --- | --- | --- |
| Category (4) | here | With order and permissions. |
| Text (0) | here | |
| Announcement (5) | here | An ordinary channel. Nobody can follow it, which the report says. |
| Voice (2) | here | With its text chat. |
| Stage (13) | here | An ordinary voice channel, which the report says. |
| Forum (15), media (16) | here | A channel with one message per post, and the post itself as the thread of that message. The message says the title and the tags. |
| Public thread (10, 11) | here | Under the message it hangs off. A thread without such a message gets a line that says who started it. |
| Private thread (12) | here | A private thread, open or archived, locked or not, with its members. See "Private threads" below. Can be turned off. |
| Directory (14), unknown kinds | aside | Named in the report. |
| `name` | here | Cut to 64 characters; the whole name stays aside. |
| `topic` | here | Cut to 256 characters; the whole topic stays aside. A forum's guidelines are its topic. Mentions in it become names (`#general`, `@Ann`), because a topic is plain text here; a time in it becomes the date in UTC. It stays when that person is renamed or hidden, until somebody edits the topic. When they are erased, see "Somebody who is erased". |
| `position`, `parent_id` | here | Text above voice in each category, as Discord draws it. |
| `rate_limit_per_user` | here | Slow mode. |
| `user_limit` | here | Up to 99. |
| `nsfw` | aside | slim-m has no age gate. The report names each channel, so that the administrator can close it to a role. |
| `permission_overwrites` | here | See Permissions. |
| `available_tags`, `applied_tags` | text | In the message of the post. |
| `archived`, `auto_archive_duration`, `locked`, `invitable` | aside | Threads here stay open. |
| `bitrate`, `rtc_region`, `video_quality_mode`, `default_*`, `flags` | aside | |
| Members of a public thread | not kept | Not read: one more request per thread, and following a thread is personal here. Those of a private thread are kept, see below. |

## Roles

| Discord | Goes to | Notes |
| --- | --- | --- |
| `name`, `position`, `hoist`, `mentionable` | here | Below the roles the Space had. Where two roles share a place, the older one is above, as on Discord. The role all bots share goes below the copied ones, so that copied administrators can add bots, unless a role that is not a bot's own is below it already. A bot that was here before and has no role of its own can then be managed (kicked, revoked, given a new token) by people whose copied role allows it; a role of its own from before the copy, or moving "Bots" up by hand, protects such a bot. |
| `color`, `colors` | here | The exact colour, with the nearest of the palette beside it for older apps, see [Role colours](#role-colours). Of a gradient only the first colour counts; the rest stays aside. |
| `permissions` | here | See Permissions. |
| `icon`, `unicode_emoji`, `tags`, `flags` | aside | |
| `managed` | here | The role of a bot, of boosters or of a subscription becomes an ordinary role, which the report says. |

## Permissions

| Discord | slim-m |
| --- | --- |
| Administrator | Administrator, but never for everyone, see below |
| View Channel, Send Messages, Attach Files, Add Reactions | the same |
| Manage Messages, Manage Channels, Manage Roles, Manage Server | the same |
| Kick Members, Ban Members, Move Members | the same |
| Create Invite, Mention Everyone, Change Nickname, Use Soundboard | the same |
| Connect, Speak | the same |
| View Audit Log | View moderation history |
| Read Message History | Has no word here: whoever sees a channel reads all of it. See Channels that hide their history. |
| Every other right | Has no word here. The report names it for each role that held it. |

- An overwrite for a role goes to that role, one for a person to their account. A channel whose overwrites equal its category's stays in step with it.
- Discord collects what all roles of a person deny and then what they allow, so an allow wins between two roles. In slim-m the deny wins. The report names every channel where that makes a difference, and nobody ever sees more than on Discord.
- The everyone role takes Discord's rights at the first import, and only into a Space with no other member yet. In a Space that is in use they stay as they are, unless the owner of the Space turns on `everyone_rights` for that copy. A later import does not undo what was set since.
- Rights with power over others never go to everyone, whatever Discord says: administrator, managing roles, channels, messages or the Space, kicking, banning, moving, mentioning everyone, and the like. A right of that kind that everyone has in the Space already stays. The report names what was held back.
- The same rights are left out of a channel's rules for everyone and for single people, because nobody would see that they came with them. A role keeps them unless a member already has it, and is handed out by hand, see People.
- View Channel of everyone in the Space is never changed. Each copied channel says for itself who sees it.

### Who can read a channel

What counts is who can read a channel on Discord, not what its rules say.
Many servers take View Channel from everyone for the whole server and give it to one role; no channel has a word about that.
So for each channel the copy works out who sees it with its history on Discord: everyone, each role on its own, and each person a rule names.
Where not everyone does, the channel here denies View Channel to everyone and allows it to the roles and people who read it there.
A role or a person that a rule keeps out on Discord is kept out here as well.
What everyone may see in the Space itself is not changed for that, so the Space's own channels stay as they are.

Nobody reads more here than there.
A test goes through the combinations of the rights of everyone and of two roles, the rules of a channel for each of them and for one person, and the rights of everyone in the Space.
The other way round it can be stricter: somebody with two roles, of which one opens a channel and the other closes it, reads it on Discord and not here, because a deny wins here.
Then an administrator changes the rule.

A role that is held back when its owner claims the account can still deny something.
What it denies is written down for that person, so that they do not see more without the role than with it.

### Channels that hide their history

On Discord somebody can see a channel and not what was said before they opened it.
Here a channel cannot do that, so the copy of such a channel is visible only to those who read its history on Discord, and to administrators.
The list to choose from marks it, and the report names it as `history_hidden`.
An administrator opens it to more people by changing who may see it.

### Channels that fewer people read since

The copy remembers who could read a channel on Discord when it was placed.
A later copy compares that with who can read it now, whether a rule of the channel changed or a right in the whole server.
Where somebody lost the channel or its history there and would still see it here, nothing new is added, and the report names the channel as `closed_on_discord`.
It goes on with the next copy after an administrator has made the channel here as strict.
A channel that an administrator opened here on purpose goes on, because nobody lost anything on Discord.
A channel that is copied for the first time gets the rules of today, whatever its category allows here.

### Private threads

A copied private thread is a private thread here, as `design.md` describes them.
Its members on Discord are its members here: with their own account when they linked or claimed it, otherwise with the copied one.
Whoever links or claims later takes the place of the copied account.
Whoever manages channels in the channel around it sees it too; on Discord that takes Manage Threads.

A later copy asks who is in each thread before it reads anything new.
Somebody who is out of it on Discord goes out here, and so does an account that is not linked any more.
Somebody who was taken out here is not let in again.
Somebody whom a member here let in stays, and also sees what a later copy brings.
When Discord does not say who is in a thread that was copied before, nothing new is added to it, and the report says so (`thread_members`).

A Space holds 5000 private threads, open and archived together.
A copy fills it to 4000 at most, so that people can still start new ones.
When there are more, the open ones come first and then those with the newest messages.
The report names each channel with the number that stayed on Discord (`private_threads_left_out`), and the number that fits is known before the start (`private_threads_fit`).
A later copy brings more of them when there are places again.
Without the option `private_threads` a later copy makes no new ones, but those that an earlier copy brought still get what is said in them.
The counts of such a channel are not compared with Discord's, which include the threads that stayed (`not_compared`).
The smaller bounds for open threads do not hold up a copy, but nobody can start another one until fewer are open.

### Power that comes with a later copy

A role that a member of the Space already has gets no new power over others from the rules of a channel that a later copy adds.
The report names the channel, the role and what was left out as `rule_rights`, and an administrator gives it by hand.

## People

| Discord | Goes to | Notes |
| --- | --- | --- |
| `id`, `username`, `global_name`, `avatar` | here | An account nobody can sign in to, `name@discord`, marked `is_imported`. Whoever linked their Discord account is their own account from the start. Pictures are fetched as soon as the people are known, beside messages and files. |
| `discriminator` | here | Only bots still have one; it becomes part of the name. |
| `bot` | here | `is_bot` on the profile. The account is no bot of this Space. Discord calls a webhook a bot too; here it is `is_webhook` alone. A bot that answers somebody does that through a webhook with its own number and stays a bot. |
| `nick`, `roles`, `joined_at` | here | The nickname is the shown name. Roles count once the person claims the account. Until then they are only shown, as `copied_roles` on the profile: the name has their colour and the card lists them, and they give no right, take no mention and count nobody. They follow what becomes of the roles here, and are left out for people who were banned and while names are hidden. A member who linked their account before the copy gets nickname and roles with it, once; their own name and picture are never touched. Whoever claims a copied account and has no picture gets the one it has, or else the one their linked Discord account brought; that happens at the claim, and once after an update for earlier claims, so a picture they remove stays away. |
| Server avatar | here | It goes before the usual picture, as on Discord, when one server was copied into the Space. With more than one, or when it is gone by the time it is fetched, the usual picture is taken. Pictures of people are asked for 512 pixels wide. |
| `premium_since`, `communication_disabled_until`, `flags`, `pending` | aside | |
| Banner, accent colour, badges, clan, status | not kept | Not sent with members, or about the person and not the server. |
| Members who never wrote | here | They wait for their owner and are in no list. |
| Bans | here | With the reason. A banned person cannot claim the old account, and neither can anybody while the Space has banned or kicked the copied account or whoever claimed it. They are no bans of the Space, because they name a Discord account and not one here. A ban that was lifted on Discord stays here until the copy is removed. |

## Messages

| Discord | Goes to | Notes |
| --- | --- | --- |
| `id`, `timestamp` | here | The id is part of the new id, so a bot finds the message again. See Numbers and times. |
| `content` | here | Up to 4000 characters, as long as slim-m allows. |
| `edited_timestamp` | here | Discord does not hand out what was written before the edit. |
| `author` | here | |
| `webhook_id`, name and picture of a webhook message | here | Both stay with each message, and a post without a picture shows the initials of its name. The account behind them has no picture of its own, so nothing shows that of another post. Each different picture is kept here once, 256 pixels wide, at most 20,000 of them, the most used first, except for the first 10,000, which come while messages are still read; the report counts the rest, which stay addresses on Discord. |
| Mentions of people | text | `\@Name` for somebody who is not here, so that nobody is meant by accident, and `@name` for a member. `copied_mentions` on the message says which account each of them is now, and the app shows a chip that leads there. It notifies nobody. |
| Mentions of roles | text | `@[Role]`, as slim-m writes them. A role whose name has a `]` is plain text. One that was gone on Discord reads `@unknown-role`. |
| Mentions of channels | here | `<#id>` with the id the channel has here. One that was not copied keeps Discord's number, which reads `#unknown-channel`. |
| Dates (`<t:...>`) | here | On the reader's own clock. In a topic it is a date in words in UTC. |
| Mentions of commands | text | The name of the command. |
| Custom emoji in text | here | `:name:` |
| `mention_everyone`, `mention_roles`, `mentions`, `mention_channels` | not kept | Say again what the text says. Old messages notify nobody. |
| `attachments` | here | Copied as they are, with name, size, spoiler mark and the waveform of voice messages at 64 points. |
| Description of an attachment, unknown fields of it | aside | slim-m has no picture description on files yet. |
| `embeds` written by a bot | here | Cards. A picture uploaded with a card becomes a file of the message, because its address runs out after a day. |
| `embeds` made from a link to a gif (`gifv`) | here | The short silent video Discord shows is fetched as a file of the message, from Discord's own copy and else from Klipy, Tenor or Giphy, and played in place of the link. When neither has it any more, the link stays. It is covered when its link stands behind a spoiler. A message copied without its gif gets it with the next copy. |
| Links to files in Discord's own store (`cdn.discordapp.com/attachments/...`, `media.discordapp.net/attachments/...`) | here | Their addresses run out, so the file is fetched like an upload, under the same limits, and Discord is asked for a new address first. When it comes, the link is taken out of a message that says nothing else, and stays where words stand around it. One in code stays code. When it is gone, the link stays and the report names the file. While Discord cannot be asked for a new address, the link stays too, and the next copy tries again. A file that came with another message of a copy is not fetched again, when channel, number and name in the link are all its own. A forward that somebody here made of the message gets the file with it. A message copied before that gets the file with the next copy, unless it was edited here. |
| `embeds` made from any other link | aside | slim-m makes its own preview of a link. |
| Icons of author and footer, video, provider | aside | |
| `reactions` | here | As a number. Who reacted takes one request per emoji and message and is not read. |
| Reactions with an emoji of another server | here | With its picture, or without one where Discord has it no longer. |
| Super reactions | aside | |
| `pinned` | here | In the order of the pins. |
| `message_reference` of a reply | here | A reply to a deleted message says so. |
| `message_reference` of a forward, `message_snapshots` | here | Text, files and cards. It leads to the original once that is copied from the channel Discord names; until then, and when the id is in use by another message here, it leads nowhere. Discord's numbers of the original and its channel are kept beside it. |
| `thread` | here | |
| `poll` | here | Question, answers, the number of votes, whether it takes several, and the end. An emoji of an answer stands before its text. |
| Custom emoji in a poll | aside | |
| `components`: buttons that open a page | here | Up to five rows. |
| Text inside `components` | text | When the message has no text of its own. |
| All other buttons and menus | aside | They only work with the bot that sent them. |
| `sticker_items` | here | As a picture. A Lottie sticker has no picture, so a line of text has its name. |
| Messages of the system (joined, boosted, pinned, ...) | text | A line in italics by the person it is about, one for each type. An unknown type says its number. |
| Thread starter (21) | not kept | Points at a message that is copied itself. |
| `activity`, `actor`, `application`, `interaction_metadata`, `call`, `role_subscription_data`, `resolved`, `purchase_notification` | aside | |
| `nonce`, `tts`, `position`, `application_id`, `flags` that say how a message was sent | not kept | `nonce` belongs to the sender's client, `position` follows from the order, `application_id` is kept with the webhook. Other flags are kept aside. |

The text as Discord sent it stays aside wherever it was changed, and wherever it mentions somebody; so do the texts of cards and forwards.
Whom a copied text means is worked out from it each time a message is read, so it follows a claimed account, one that was given back and one that was deleted.
While the names of copied people are hidden, only members, bots and webhooks are named beside a text.
A message that was edited here says nothing about that any more, because other words may stand in it.
Who somebody is stands in many other fields as well: who made an emoji, an event or a webhook, who used a command, who is seen in a clip.
Those fields are not kept, here or with the server.

### Somebody who is erased

Their messages go, with everything kept beside them.
In what others wrote, each mention of them says "Deleted user", in messages, cards, forwards and topics, and the search follows.
That holds for a forward that somebody passed on here as well, as long as the copied one it came from is still there.
What Discord had sent says which of the names in a text were mentions, so a name that somebody typed stays.
A message that was edited here stays as it was written, name and all, and so do its earlier versions.
Numbers and links to a profile that somebody typed stay as sent, and so do titles, author names and footers of cards.
A deleted message has no text left, but a report of one keeps what it said for the moderators, name and all.
Where a text does not fit what Discord had sent, the name stays as well, and the server's log says in how many messages.
A topic changes only where it still says what the copy wrote, with a name of theirs that is known here.
Their number is made zero in everything that is kept aside, and a copy that is over forgets it when they were the one who allowed it.

## Numbers and times

- Channels, threads, roles, people, emoji and messages keep the number they had on Discord, and the Space takes the server's number at the first copy.
  A second server copied into the same Space leaves that number as it is.
  It stays also when the copy is removed, because bots were told it; only the first copy of another server after that gives the Space a new one.
- A member goes by the number they have on Discord as soon as their link is known and something of the server was copied, whichever came first.
  When somebody else links the same Discord account and claims it later, the number goes to them.
  When a member deletes their account, or a copied person is erased, the account that stood for them gets a number that says nothing, and the real one leads nowhere.
- A thread and the message it hangs off share one number, as on Discord. A line that was made here for a forum post or a loose thread has a number of its own.
- Where something made here goes by the same number already, it keeps it, and the copied object gets a new one. That takes intent or an unlikely accident.
- Within a channel the time never falls from one message to the next.
  What was said on Discord while the copy ran arrives after what was said here in the meantime. If it is older, it shows the time of the message above it, and its own time is kept aside. The report counts these as `time_moved`.
- What an administrator deletes here during a copy stays deleted. A new copy brings deleted channels back, with the messages that went with them in their old places, but no deleted roles. A message that was deleted on its own before stays deleted.
- What a copy brings is news to nobody. Whoever never opened a copied channel counts as having read its history, and whoever had read to the end still has after a second copy added to it.

## Emoji and stickers

| Discord | Goes to | Notes |
| --- | --- | --- |
| Emoji: picture, name, `animated` | here | Names are lower case here. A name that is taken gets a number, which the report says. |
| Emoji: `roles`, `managed`, `available`, `require_colons` | aside | Everybody can use an emoji here. |
| Emoji beyond the Space's own limit | here | The limit is raised to the number of emoji, which the report says. It leaves no room for another one. |
| Stickers of the server | here | As custom emoji, since slim-m has no stickers. The report says how many came. The name is in lower case with `_` for spaces and without what an emoji name cannot have; one with letters of another script is `sticker` where nothing is left of it, and the report has both names. Those that were sent are pictures in their messages. |
| Lottie stickers of the server | aside | They have no picture that could be an emoji. The report names them. |

Emoji of other servers, and those the server had deleted, belong to the copied messages alone.
The server asks Discord's public file store for each picture once, without the bot, and keeps it; no reader's app asks Discord.
They are in no picker, do not count towards the emoji limit, and become a plain name in a new message.
One that Discord has no picture of any more is its name in the text, and a sign for a missing picture on a reaction.
`GET /emoji` tells a member only of those that stand in a channel they may read.
A program can remove one like any other emoji (`DELETE /emoji/{id}`, for whoever manages emoji); the app has no button for it.
A Space export has them with the name they had on Discord.

The same runs once after the update in a Space that was copied before, from what was kept, and brings the reactions, the names of Lottie stickers and the pictures of gif stickers.
It goes on by itself after a restart, and looks every hour for what Discord did not hand out.
Every message that changes is sent to connected apps and bots as an edit.
Forwarded stickers in messages from before cannot come back, because nothing of them was kept.
The same holds for a reaction with a deleted emoji that Discord gave no name for, unless another reaction of that message was kept beside it.
Emoji in the titles and field names of cards, in poll answers and in topics stay names.

### Emoji, stickers and sounds that did not come at first

Discord's file store hands out emoji (`emojis/<id>`), stickers (`stickers/<id>`) and sounds (`soundboard-sounds/<id>`) without a bot.
A moving emoji is asked for as WebP first, because one that was uploaded as WebP or AVIF is refused as GIF.
A picture that is too large for an emoji is asked for again in a smaller size.
Where one address fails, the next one is asked; a moving emoji becomes a still picture only when the others failed for hours.

What the file store does not hand out during a copy is asked for again: a few times by the copy, then by the server, later each time, for several days.
The same look brings what a Space that was copied before is missing, from the lists that were kept.
Nothing comes twice: an emoji or a sound that somebody removed or renamed here stays as they left it, also after a new copy.
An emoji that somebody had added here already, with the same name and the same picture, is taken as it is and stays when the copied server is removed.
An emoji that comes after its messages takes its place in them, in the text and in the reactions, so that there is one of it and not two.
Only a copy that ended well is completed by itself.
One that an administrator cancelled, that failed, or that was stopped on Discord is not; a new copy does that.
The report shows how things are now, so names leave it when they have come.

Sounds are stored as Discord sends them, as MP3 or Ogg.
One whose emoji belongs to another server has none here.

## How the copy is compared

Discord's search counts the messages of a channel together with its threads, between any two ids.
The copy keeps the same count: what is here, plus what was left out on purpose, minus what was made here.
Where the two differ, the stretch of time that holds the difference is halved until about a thousand messages are left, and only those are read again.
A missing and a surplus message in the same stretch would cancel each other out in a count.
In a first copy that takes a fault twice over; the option `check: full` reads everything twice and finds that as well.
Discord's count runs about a minute late, so the last five minutes before the copy began are not compared.

Without the right to read the history Discord answers with an empty list and no error.
An answer can also be empty by mistake, and what is deleted here does not come back.
So an empty page never counts by itself: it is asked for again with the last message that was read in it.
When older ones come with it, the reading goes on from there.
It is the end when only that message comes back, or when the oldest message Discord shows is not older.
When everything stays empty, Discord is asked three times within seven seconds, and the bot's rights, worked out from the server, its roles and the channel's rules, must say each time that it may read there.
A channel where it may not is named in the report as `no_access`, and nothing is deleted in it.

The Message Content Intent can be switched off while a copy runs, and then Discord sends messages without text, files and cards and no error.
So when a message has nothing in it, which hardly any has, Discord is asked whether the switch is on.
While it is off the copy pauses and says so, that page is not stored, and going on reads it again.
A message that is here without any content although Discord has some gets it from the next copy that reads the channel again.

## Copying again

A server is moved in two steps: a first copy while everybody is still there, and another one when they have moved, for what happened since.
The other one has to bring all of it, and Discord tells of an edit in no list and no count.
So it reads every channel again from the newest message to the oldest and compares each message with the one here.

- What was written since is added in its place: in channels, threads, posts and channels that are new.
- What was edited since gets its new text, cards, buttons and files.
- What was deleted since goes, as described below.
  A thread that hung off such a message stays, and gets a line "started a thread" to hang off, as on a first copy.
- Reactions and votes are brought up to date, although they change without an edit.
- What was pinned since is pinned here too.
- A message whose time of editing is the same is left alone, so nothing is written for what did not change.

While the sync runs ([link.md](link.md)) nothing has to be copied again.
Doing it all the same does no harm: both give a message the same id, so nothing is there twice, and the sync goes on beside the copy.
A copy leaves out what our own webhooks wrote there, also after the sync ended, because those answers are here already.
A sync that was paused goes on where it was, also after days, without a copy in between.

It takes as long as reading takes, about a second for a hundred messages in the largest channel, but files that are here are not loaded again.
Stopped in the middle, it goes on in each channel where it was: after every page of a hundred messages it writes down how far it is.
What is gone on Discord is written down as well and deleted at the end of the channel, when it is known how much it is.
What somebody edits or deletes on Discord in the part that was read already comes with the next copy, so do not leave a copy paused for days.
A copy that was cancelled is not gone on with: the next one reads everything again.
The option `check: quick` compares the counts and reads only the newest thousand messages of each channel again.
It misses edits of older messages, and a message that was added and another that was deleted in the same stretch.

These are not brought up to date in what an earlier copy made, because the Space may have changed them on purpose: names, topics and order of channels, rules, roles, and pins that were taken off.

## What was deleted on Discord

It is deleted here as well:

- A message that is missing between others that Discord still shows was deleted there, and it goes here, however many there are.
- Where Discord shows nothing of a channel at all, although the bot may read it, this is counted over the whole copy, because a fault at Discord can empty every channel at once. Up to a hundred messages in all go. With more, none of them is deleted, the report says `many_gone`, and the owner of the Space decides for each channel.
  When three quarters or more of everything copied would go that way, Discord is not believed: the copy pauses and says why, and going on reads those channels once more.
  When Discord shows nothing there again, the copy does not pause a second time. The report says `nearly_all_gone`, each of those channels is a question to the owner with the number of its messages, and nothing goes without an answer, however little it is.
- A channel or thread that is gone on Discord stays here, the report says `channel_gone`, and the owner decides whether it goes as well.
- What went because Discord showed nothing comes back with the next copy when Discord shows it after all, and the report counts it under `repaired`. A message that its author deleted on Discord or that somebody deleted here stays deleted.
- When a reading stops halfway, it deletes nothing.

The owner answers each of these questions once, with delete or keep.
What members of the Space wrote in such a channel stays, and the channel with it.

## More than one server

Several Discord servers can be copied into one Space, one after the other; decided by the project's owner on 2026-12-22.
Each keeps its own channels, roles, emoji and people, also when two of them have the same names.
Somebody who is in more than one of them is one person here.
Only one copy or removal runs at a time, and a removal takes the last server out and leaves the others alone.

## Removing a copy

The owner of the Space takes the last copied server out again by typing its name.
Where another server was copied into the same Space as well, nothing of that one goes.
It runs in the background, in blocks, and goes on after a restart; no new copy begins before it is done.

| Goes | Stays |
| --- | --- |
| Messages, files, reactions and threads that were copied | What members wrote here, also those who have deleted their account since |
| Channels and categories without anything of members | A channel in which members wrote, opened a thread, drew on the canvas or have a module writing, with only that in it; the last channel of the Space |
| Roles no member has | Roles a member has |
| Emoji, and the banner if it came with this server and nobody chose another since | Name and picture of the Space, and what everyone may do |
| People who did not claim their account, with their pictures | Messages that somebody claimed as theirs |
| The numbers from Discord but for the server's, the token, the reports | Who asked to be left out, so that no later copy brings them back |

Reactions and votes of members on a copied message go with it.
A forward shows the words of another message, so it goes with that one, also when the person who forwarded it has claimed their account. What the forwarded message itself was, claimed or not, decides, and not who forwarded it.
A copied message that a thread of members hangs off stays in its place without its words and its author.
A later copy puts everything back, also between what stayed.
Something that cannot go because another part of the database still names it stays out of sight, and the removal goes on with the rest.
When the server stops in the middle of a removal, it goes on with what is left. The numbers shown at the end can then be a little too low or too high, because the last step may be counted twice or not at all.

## What was weighed

- **Extended slim-m**: accounts marked as imported, reactions and poll votes without a person (`imported_reactions`, `imported_poll_votes`), and channel counters that start at 2^40.
- **Side table instead of a new feature**: events, AutoMod, onboarding, age gate, picture descriptions. Each is a product decision of its own. The data waits, so a later version can use it without Discord.
- **Text instead of a new feature**: system messages, forum titles and tags.

## How copied text reads in the app

The stored text is as described above; these are rules of the app and need no new copy.

- `__underline__`, `***bold italic***`, `> ` and `>>> ` read as on Discord, in what is written in slim-m too. A `>` with no space after it is no quote.
  A `>>> ` quote ends at a code block, where Discord goes on after it.
- In messages written in slim-m before, `__init__` outside backticks is now underlined (it was italic), and `>word` is no longer a quote.
- A link to a Discord message (`discord.com/channels/...`, also `ptb.`, `canary.` and `discordapp.com`) opens the copy, when there is one that the reader may see; otherwise it opens Discord. `GET /copied-messages/{number}` answers the same 404 for no copy and for a hidden one.
- `[words](address)` stays a link after its author claimed their account: what is older than the account was copied, and was not written here.
  A copied message written after its author's account here was made, or edited here since, still shows the brackets.

## Role colours

A copied role has the exact colour Discord sent, as `roles.color_rgb` ([0176](../decisions/0176-exact-role-colours.md)).
`roles.color` holds the nearest of ten, or a neutral one for white, grey and nearly black, for an app that knows only those.
The app moves a colour far enough to be read on the theme and changes nothing that is stored.

## Copies made by an older server

A server that learned to show people better puts right what it stored before at its next start, without the bot.
It works in small steps beside everything else and goes on after a restart.
The banner, the pictures of claimed accounts, bots, roles, pictures of people and then the emoji of messages come one after another, so that a small server never holds the pictures of two of them.
Role colours are looked at once, at that start or before a new copy lays its first role (`copied_roles_exact` in `server_meta`).
The rest is looked at in every start until the pictures are there (`copied_people_mended`).
While a copy runs it waits for the next start; one that is only paused keeps nothing from coming.
What changed in a thread is not told to open apps, which do not list threads: whoever opens it reads it anew.
When stickers came back, the last report no longer names them as missing.
A new copy that fetched pictures sets both marks itself.

- Webhooks were shown as one person. Name and picture of every post were kept all along and appear at once.
- A bot that left counts as a webhook when the first message that was copied answered somebody. It is a bot again when any of its messages says that it answered. When none does, it stays a webhook: the list of the server's webhooks, where the bot could read it, is no proof, because deleted webhooks are missing from it too. This is looked at after every copy as well.
- Server avatars were kept by name. The pictures are fetched from Discord's open file store, and the usual ones once more in 512 pixels, unless the copy left pictures out. Somebody whose pictures are both gone keeps the one that is here. After five failures in a row, or when not one picture came, the next start tries again.
- Roles get the exact colour that was kept from Discord, unless somebody here gave them another one or took it away. Whoever picks a colour after that keeps it, whatever is copied later. Somebody who had picked the very colour an older server would have given cannot be told from nobody, so that role gets the exact one too. A role that got another colour on Discord between two older copies keeps the one it has here, because the colour it was copied with is not stored any more.
- Roles of people who have not joined were kept and appear at once.

Pictures of webhook posts stay as they were fetched, 256 pixels wide.
An app older than exact colours shows the nearest of its ten. For white, grey and nearly black it shows the colour of the next lower role instead, or none.

## What the client does not draw yet

- The number of reactions of an imported message has no list of people behind it.

## What cannot be the same

- **Nobody can sign in for somebody else.** The history belongs to accounts that wait. A person gets theirs by linking their Discord account, or with a code from an administrator who knows them.
- **Private messages** are not visible to any bot, and are not part of a server.
- **Somebody whose role is unknown** because the bot has no Server Members intent waits without roles, and claims none.
- **Channels the bot may not see** are missing. The report names each one.
- **Who reacted and who voted** is missing, only the numbers are here.
- **Earlier versions of edited messages** and **deleted messages** are not handed out by Discord.
- **Changes while it copies**: new messages and deletions are caught up before it ends.
  An edit, a reaction or a vote that comes after its message was copied is not noticed by the same copy, because no list or count of Discord shows it. The next copy finds it. A preview that Discord adds to a link later is no edit, and is not noticed.
- **Names inside the text** of a message stay when the names of people are hidden, and when a person is removed only their own messages go. The number of a removed person is taken out of the original text of messages that mention them.
- **Roles are from the day of the copy.** Decided by the project's owner on 2026-12-22: somebody who claims their account gets the roles they had when the server was last copied, and Discord is not asked again. Roles with power over others, in the whole Space or by the rules of one channel, are held back until an administrator gives them.
- **Somebody who cuts the link** to their Discord account keeps what was moved to them until then. What the same person says on Discord after that goes to a copied account again, and to the member once they link it again.
- **Somebody who came by a code** is that person for later copies as well, until somebody links that Discord account, or they link another one: a link proves it, so it says more than an administrator. What is theirs by then stays theirs.
