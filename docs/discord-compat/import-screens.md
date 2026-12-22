<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# What the screens for copying a Discord server need

The server side is done; this is for whoever builds the screens.
The routes are under the tag `discord-import` in `schema/openapi.yaml`, the client binding is `SlimmApiDiscordImport`.
Everything here is for administrators only.

## The way through

| `state` | What it means | What the screen offers |
| --- | --- | --- |
| no import | Nobody started one. | A field for the bot's token, with the steps to make a bot. |
| `waiting` | The owner of the Discord server has to agree. | `code` in large type, the words `/move code`, how long it still works, New code, Cancel. |
| `ready` | The owner agreed, `guild_name` is known. | The channels to choose, the options, Start, Cancel. |
| `running` | It copies. | Counts, time left, Pause, Cancel. |
| `paused` | By hand, or by itself with a `problem`. | The problem, Continue, Cancel. |
| `done` | Finished. | The report, and a new import that fetches what is new. |
| `cancelled` | Stopped by hand. What was copied stays. | A new import. |
| `failed` | The owner ended it, the server changed hands, or the token stopped working. | The problem and a new import, which goes on from what is there. |

Ask `GET /discord-import` every two or three seconds while a state can change by itself: `waiting` and `running`.
There is no live event for it.

## Before the token

The administrator makes a bot in Discord's developer portal and invites it to the server.
Three things go wrong there, so the screen should name them:

- **Message Content intent** is needed. Without it Discord sends empty messages, and the server refuses the bot.
- **Server Members intent** is needed for people who never wrote and for the roles of members. Without it the import runs and the report says what is missing.
- The bot needs to see every channel that should be copied. Administrator is the simple way, for the time of the import.

The server answers a refused token with 409 and a sentence that can be shown as it is.
The token is a password: use a hidden field and do not keep it in the client. No answer ever returns it, and it is deleted when the import ends.

## The code

- Only the owner of the Discord server can agree. An administrator of it who types the command is refused, so the screen should say "the owner", not "an administrator".
- A code works for 15 minutes and once. `code_seconds_left` says how long; New code makes the old one useless.
- The owner sees the address in `space`. Show it too, so that both can compare.
- While `space_confirmed` is false, the address comes from the request that began the copy, and the bot asks the owner to check it. Show a hint that whoever runs the server can set it: it is taken from `SLIMM_DISCORD_REDIRECT_URI`, the address for linking Discord accounts.
- The public bot is called "Move to slim-m". `bot_name` is the name of the bot in use.

## Choosing channels

`GET /discord-import/channels` may take up to ten seconds, because Discord counts slowly.
A channel without `messages` was not counted in time.
Discord hands out about 100 messages a second for each channel and reads channels side by side, so the largest chosen channel decides how long it takes.
A channel with `history_hidden` is copied for administrators only, because on Discord somebody sees it but not its history. Mark it in the list and say so before Start.
In a Space nobody else uses yet, the first copy gives everyone the rights they have on Discord. In a Space that is in use they stay as they are, unless `everyone_rights` is on; offer it as a switch, off by default. Rights with power over others are never among them.
A good line below the list is the largest number divided by 100, as time.

Options worth a switch, all on by default: name and picture of the server, files, pictures of people, private threads.
`check` belongs behind "Advanced": `full` reads everything twice.

## While it runs

- `messages_expected` comes from Discord and is not exact, so a bar can stand at 99 or pass 100. Stop it at 100.
- `seconds_left` is missing until there is a speed.
- Everybody can use the Space meanwhile. New messages take their place after the history.
- A channel that is being copied fills from newest to oldest. A client that reaches the oldest message so far believes that the channel begins there, because the page is shorter than it asked for. The client should show "History is still being copied" there, or ask again when the reader comes back.
- It also pauses when the live line to Discord is down for five minutes, because the owner could not stop the copy meanwhile. Continue works once Discord is back.
- A short fault of the server itself is tried again without a word. It pauses with a `problem` when that does not help, or when the disk is nearly full; Continue goes on from the same place.
- Files arrive after their messages. A client that has the message open sees them after it loads the channel again.

## The report

`differences` is a list of kind, subject, detail and count. Group it by `kind`:

| Kind | Meaning |
| --- | --- |
| `no_access`, `not_read` | The bot was not allowed to read this. Worth a second import after the right is given. |
| `channel_left_out`, `file_missing`, `emoji_left_out`, `thread_unplaced`, `thread_hidden`, `count` | Something is not here. |
| `history_hidden` | Only administrators see this channel until one of them opens it. |
| `closed_on_discord` | Nothing new was copied, because fewer people may read it on Discord than here. |
| `many_gone` | Many messages are not on Discord any more. None was deleted here; somebody should look. |
| `everyone_held_back`, `everyone_kept` | What everyone may do on Discord and not here. |
| `rule_rights` | Rights over others that a channel's rules gave to everyone or to one person. |
| `repaired` | The check found and fixed something. Nothing to do. |
| `role_rights`, `role_rules`, `managed_role`, `age_restricted`, `private_thread` | Rights that differ. The administrator should read these before inviting people. |
| `announcement`, `stage`, `forum`, `name_cut`, `topic_cut`, `time_moved`, `emoji_renamed`, `reply_without_original`, `same_file_twice`, `avatars`, `picture`, `bans` | Looks different from Discord. |
| `message_part`, `kept_only` | Kept but shown nowhere. |

Unknown kinds may come later; show subject and detail.

## People

- `is_imported` on a profile draws the badge "From Discord". The badge is built. The profile card should offer no direct message, call or moderation, because nobody is behind the account.
- A person claims their messages by linking Discord in their account settings. Say so on the profile card of an imported person, and on the screen for linked accounts.
- Roles that hold power over others are not handed over by linking; an administrator gives them by hand. `held_back` lists the members and the roles they still miss, and gets shorter by itself when a role is given.
- `PUT /discord-import/names` with `shown: false` shows everybody who has no account here as "Discord member" without a picture, and their account name says nothing either. Names inside the text of messages stay.
- `DELETE /discord-import/people/{user_id}` is for somebody who wants their words removed without having an account here. It deletes their messages for good, and a later import does not bring them back. It needs a confirmation.

## Removing a copy

Offer it when `import` is over and not null. `POST /discord-import/removal` takes `guild_name`, which the administrator types.
Say before it what goes and what stays; the table is in `mapping.md` under "Removing a copy".
While `removal.finished_at` is missing it goes on: show the counts and no way to begin a new copy, which the server would refuse.
Afterwards `kept` names what stayed because members use it.
