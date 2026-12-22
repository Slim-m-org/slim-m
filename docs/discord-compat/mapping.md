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
| `name`, `icon` | here | Name and picture of the Space, unless the administrator turns that off. An animated icon becomes a still picture. |
| `description`, `banner`, `splash`, `discovery_splash` | aside | Only the hashes of the pictures are kept, not the pictures. |
| `owner_id` | aside | Decides who may allow the import. It gives no rights here. |
| `rules_channel_id`, `system_channel_id`, `afk_channel_id`, `afk_timeout`, `public_updates_channel_id` | aside | The administrator sets their own in the Space. |
| `verification_level`, `explicit_content_filter`, `default_message_notifications`, `mfa_level`, `nsfw_level` | aside | No such setting. |
| `features`, `premium_*`, `vanity_url_code`, `preferred_locale`, every other field | aside | |
| Scheduled events, soundboard sounds, AutoMod rules, onboarding, welcome screen | aside | Listed in the report with their number. The sound files are not fetched. |
| Webhooks | aside | Without token and address, which are secrets. The bot API and the link make their own. |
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
| Private thread (12) | here | A channel that only administrators see, in a category "Private threads", because a thread here is open to everybody in its channel. Can be turned off. |
| Directory (14), unknown kinds | aside | Named in the report. |
| `name` | here | Cut to 64 characters; the whole name stays aside. |
| `topic` | here | Cut to 256 characters; the whole topic stays aside. A forum's guidelines are its topic. |
| `position`, `parent_id` | here | Text above voice in each category, as Discord draws it. |
| `rate_limit_per_user` | here | Slow mode. |
| `user_limit` | here | Up to 99. |
| `nsfw` | aside | slim-m has no age gate. The report names each channel, so that the administrator can close it to a role. |
| `permission_overwrites` | here | See Permissions. |
| `available_tags`, `applied_tags` | text | In the message of the post. |
| `archived`, `auto_archive_duration`, `locked`, `invitable` | aside | Threads here stay open. |
| `bitrate`, `rtc_region`, `video_quality_mode`, `default_*`, `flags` | aside | |
| Thread members | not kept | Not read: one more request per thread, and following a thread is personal here. |

## Roles

| Discord | Goes to | Notes |
| --- | --- | --- |
| `name`, `position`, `hoist`, `mentionable` | here | Where two roles share a place, the older one is above, as on Discord. |
| `color`, `colors` | here | The nearest of the ten role colours. The exact colour stays aside. |
| `permissions` | here | See Permissions. |
| `icon`, `unicode_emoji`, `tags`, `flags` | aside | |
| `managed` | here | The role of a bot, of boosters or of a subscription becomes an ordinary role, which the report says. |

## Permissions

| Discord | slim-m |
| --- | --- |
| Administrator | Administrator, but never for everyone |
| View Channel, Send Messages, Attach Files, Add Reactions | the same |
| Manage Messages, Manage Channels, Manage Roles, Manage Server | the same |
| Kick Members, Ban Members, Move Members | the same |
| Create Invite, Mention Everyone, Change Nickname, Use Soundboard | the same |
| Connect, Speak | the same |
| View Audit Log | View moderation history |
| Every other right | Has no word here. The report names it for each role that held it. |

- An overwrite for a role goes to that role, one for a person to their account. A channel whose overwrites equal its category's stays in step with it.
- Discord collects what all roles of a person deny and then what they allow, so an allow wins between two roles. In slim-m the deny wins. The report names every channel where that makes a difference, and nobody ever sees more than on Discord.
- The everyone role takes Discord's rights only at the first import, so that a later one does not undo what the administrator set since.

## People

| Discord | Goes to | Notes |
| --- | --- | --- |
| `id`, `username`, `global_name`, `avatar` | here | An account nobody can sign in to, `name@discord`, marked `is_imported`. Whoever linked their Discord account is their own account from the start. |
| `discriminator` | here | Only bots still have one; it becomes part of the name. |
| `bot` | here | `is_bot` on the profile. The account is no bot of this Space. |
| `nick`, `roles`, `joined_at` | here | The nickname is the shown name. Roles count once the person claims the account. |
| Server avatar, `premium_since`, `communication_disabled_until`, `flags`, `pending` | aside | |
| Banner, accent colour, badges, clan, status | not kept | Not sent with members, or about the person and not the server. |
| Members who never wrote | here | They wait for their owner and are in no list. |
| Bans | here | With the reason. A banned person cannot claim the old account. They are no bans of the Space, because they name a Discord account and not one here. |

## Messages

| Discord | Goes to | Notes |
| --- | --- | --- |
| `id`, `timestamp` | here | The id is part of the new id, so a bot finds the message again. See Numbers and times. |
| `content` | here | Up to 4000 characters, as long as slim-m allows. |
| `edited_timestamp` | here | Discord does not hand out what was written before the edit. |
| `author` | here | |
| `webhook_id`, name and picture of a webhook message | here | The name stays with each message, the picture aside. |
| Mentions of people | text | `\@Name` for somebody who is not here, so that nobody is meant by accident, and `@name` for a member. |
| Mentions of roles | text | `@[Role]`, as slim-m writes them. A role whose name has a `]` is plain text. |
| Mentions of channels | here | `<#id>` with the id the channel has here. One that was not copied keeps Discord's number. |
| Dates (`<t:...>`) and mentions of commands | text | A date in words in UTC, and the name of the command. |
| Custom emoji in text | here | `:name:` |
| `mention_everyone`, `mention_roles`, `mentions`, `mention_channels` | not kept | Say again what the text says. Old messages notify nobody. |
| `attachments` | here | Copied as they are, with name, size, spoiler mark and the waveform of voice messages at 64 points. |
| Description of an attachment, unknown fields of it | aside | slim-m has no picture description on files yet. |
| `embeds` written by a bot | here | Cards. A picture uploaded with a card becomes a file of the message, because its address runs out after a day. |
| `embeds` made from a link | aside | slim-m makes its own preview of a link. |
| Icons of author and footer, video, provider | aside | |
| `reactions` | here | As a number. Who reacted takes one request per emoji and message and is not read. |
| Reactions with an emoji of another server, super reactions | aside | |
| `pinned` | here | In the order of the pins. |
| `message_reference` of a reply | here | A reply to a deleted message says so. |
| `message_reference` of a forward, `message_snapshots` | here | Text, files and cards. |
| `thread` | here | |
| `poll` | here | Question, answers, the number of votes, and the end. An emoji of an answer stands before its text. |
| More than one vote in a poll, custom emoji in it | aside | A poll here takes one vote. |
| `components`: buttons that open a page | here | Up to five rows. |
| Text inside `components` | text | When the message has no text of its own. |
| All other buttons and menus | aside | They only work with the bot that sent them. |
| `sticker_items` | here | As a picture. A Lottie sticker has no picture and stays aside. |
| Messages of the system (joined, boosted, pinned, ...) | text | A line in italics by the person it is about, one for each type. An unknown type says its number. |
| Thread starter (21) | not kept | Points at a message that is copied itself. |
| `activity`, `actor`, `application`, `interaction_metadata`, `call`, `role_subscription_data`, `resolved`, `purchase_notification` | aside | |
| `nonce`, `tts`, `position`, `application_id`, `flags` that say how a message was sent | not kept | `nonce` belongs to the sender's client, `position` follows from the order, `application_id` is kept with the webhook. Other flags are kept aside. |

The text as Discord sent it stays aside wherever it was changed.

## Numbers and times

- Channels, threads, roles, people, emoji and messages keep the number they had on Discord, and the Space takes the server's number at the first copy.
  A second server copied into the same Space leaves that number as it is.
- A thread and the message it hangs off share one number, as on Discord. A line that was made here for a forum post or a loose thread has a number of its own.
- Where something made here goes by the same number already, it keeps it, and the copied object gets a new one. That takes intent or an unlikely accident.
- Within a channel the time never falls from one message to the next.
  What was said on Discord while the copy ran arrives after what was said here in the meantime. If it is older, it shows the time of the message above it, and its own time is kept aside. The report counts these as `time_moved`.
- What an administrator deletes here during a copy stays deleted. A new copy brings deleted channels back, but no deleted roles.

## Emoji and stickers

| Discord | Goes to | Notes |
| --- | --- | --- |
| Emoji: picture, name, `animated` | here | Names are lower case here. A name that is taken gets a number, which the report says. |
| Emoji: `roles`, `managed`, `available`, `require_colons` | aside | Everybody can use an emoji here. |
| Emoji beyond what a Space can hold | aside | Named in the report. |
| Stickers of the server | aside | slim-m has no stickers. Those that were sent are pictures in their messages. |

## How the copy is compared

Discord's search counts the messages of a channel together with its threads, between any two ids.
The copy keeps the same count: what is here, plus what was left out on purpose, minus what was made here.
Where the two differ, the stretch of time that holds the difference is halved until about a thousand messages are left, and only those are read again.
A missing and a surplus message in the same channel would cancel each other out in a count; the option `check: full` reads everything twice and finds that as well.
Discord's count runs about a minute late, so the last five minutes before the copy began are not compared.

## What was weighed

- **Extended slim-m**: accounts marked as imported, reactions and poll votes without a person (`imported_reactions`, `imported_poll_votes`), and channel counters that start at 2^40.
- **Side table instead of a new feature**: stickers, events, AutoMod, onboarding, age gate, exact colours, picture descriptions. Each is a product decision of its own. The data waits, so a later version can use it without Discord.
- **Text instead of a new feature**: system messages, forum titles and tags.

## What the client does not draw yet

- The number of reactions of an imported message has no list of people behind it.

## What cannot be the same

- **Nobody can sign in for somebody else.** The history belongs to accounts that wait. A person gets theirs by linking their Discord account.
- **Private messages** are not visible to any bot, and are not part of a server.
- **Channels the bot may not see** are missing. The report names each one.
- **Who reacted and who voted** is missing, only the numbers are here.
- **Earlier versions of edited messages** and **deleted messages** are not handed out by Discord.
- **Changes while it copies**: new messages and deletions are caught up before it ends.
  An edit, a reaction or a card that changes after its message was copied is not noticed, because no list or count of Discord shows it.
  The two-way link follows such changes from the moment it runs.
- **Names inside the text** of a message stay when the names of people are hidden, and when a person is removed only their own messages go. The number of a removed person can still stand in the original text of messages that mention them.
- **Roles are from the day of the copy.** Somebody who lost a role on Discord afterwards still gets it when they claim their account, and with it the channels it opens, unless it holds power over others.
