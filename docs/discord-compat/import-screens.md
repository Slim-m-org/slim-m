<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# What the screens for copying a Discord server need

The server side is done; this is for whoever builds the screens.
The routes are under the tag `discord-import` in `schema/openapi.yaml`, the client binding is `SlimmApiDiscordImport`.
Moving a server is for the owner of the Space alone, from looking at it to taking it out (decided on 2026-12-22); another administrator gets 403 with a sentence that says so.
Two things about one person stay with every administrator: a claim code, and removing what somebody wrote.

## The way through

| `state` | What it means | What the screen offers |
| --- | --- | --- |
| no import | Nobody started one. | A field for the bot's token, with the steps to make a bot. |
| `waiting` | The owner of the Discord server has to agree. | `code` in large type and copied alone, how to use it (choose `/move start` at Discord and paste it into the field `code`; the whole command pasted as text is only a message), how long it still works, New code, Cancel. |
| `ready` | The owner agreed, `guild_name` is known. | The channels to choose, the options, Start, Cancel. |
| `running` | It copies. | Counts, time left, Pause, Cancel. |
| `paused` | By hand, or by itself with a `problem`. | The problem, Continue, Cancel. |
| `done` | Finished. | The report, and a new import that fetches what is new. |
| `cancelled` | Stopped by hand. What was copied stays. | A new import. |
| `failed` | The owner ended it, the server changed hands, the bot was removed, or nothing happened for 14 days. | The problem and a new import, which goes on from what is there. |

`problem_code` says why it waits or failed, as a word the app has its own sentence for; `problem` is the same in English for a word it does not know:

| `problem_code` | What helps |
| --- | --- |
| `token_refused` | A field for a new token of the same bot, which goes to `POST /discord-import/token`. A paused copy runs on where it was, `ready` stays, `waiting` gets a new code. A wrong token or one of another bot is refused with 409 and changes nothing. |
| `no_message_content` | Switch on Message Content Intent, then Continue. |
| `discord_away` | Continue later. |
| `disk_full` | Free space on this server, then Continue. |
| `server_problem` | Continue; the log of the server says more. |
| `emptied` | Continue looks again, see "While it runs". |
| `bot_removed`, `owner_stopped`, `owner_changed`, `expired` | It is over; a new import goes on from what is here. |

Discord's refusal of a token is noticed when something is asked of it: at once while it copies, and in `waiting` or `ready` with a new code, the list of channels or Start.

On the screen of the copy, ask `GET /discord-import` every two or three seconds while a state can change by itself: `waiting` and `running`.
Elsewhere in the app wait for the live event `discord_import.changed`, which reaches the owner's apps alone and carries nothing: a copy began, went on to its next part, paused, went on or ended, so ask once.
It does not come for every count, so a line outside the screen asks every 20 seconds while a copy runs, and never otherwise.

While `problem_code` is `token_refused` the bot is not signed in, so nobody hears `/move stop` at Discord: the copy waits paused until it gets a token or is cancelled in the Space.
If the server changed hands or the bot was removed meanwhile, the new token ends the copy instead of going on.

## Before the token

The owner of the Space makes a bot in Discord's developer portal and invites it to the server.
Three things go wrong there, so the screen should name them:

- **Message Content intent** is needed. Without it Discord sends empty messages, and the server refuses the bot.
- **Server Members intent** is needed for people who never wrote and for the roles of members. Without it the import runs and the report says what is missing.
- The bot needs to see every channel that should be copied. Administrator is the simple way, for the time of the import.

The bot need not be in a server yet when its token is typed.
`invite_url` is the address where the owner of the Discord server lets it in, with the rights it needs; show it as a button while `state` is `waiting`.
The server answers a refused token with 409 and a sentence that can be shown as it is.
The token is a password: use a hidden field and do not keep it in the client. No answer ever returns it, and it is deleted when the import ends.
Discord still takes it after that, so every screen of a copy with a bot of the owner's own that is over says: "Reset your bot's token at Discord now, or delete the bot if you no longer need it."

## The code

- Only the owner of the Discord server can agree. An administrator of it who types the command is refused, so the screen should say "the owner", not "an administrator".
- A code works for 15 minutes and once. `code_seconds_left` says how long; New code makes the old one useless.
- The owner sees the address in `space`. Show it too, so that both can compare.
- While `space_confirmed` is false, the address comes from the request that began the copy, and the bot asks the owner to check it. Show a hint that whoever runs the server can set it: it is taken from `SLIMM_DISCORD_REDIRECT_URI`, the address for linking Discord accounts.
- `bot_name` is the name of the bot that reads. No screen has a fixed name for one.
- `bot_of_host` is true when the bot belongs to whoever hosts the Space, see `hosted-move.md`. The owner never had its token, so say nothing about one, not when it is over and not when it is refused.

## Choosing channels

The first `GET /discord-import/channels` may take up to ten seconds, because Discord counts slowly.
The counting goes on after that, the largest channels first: while a channel has `counting`, ask again every few seconds.
It stops when the copy starts.
Without `counting`, a missing `messages` is a number Discord did not say.
In a Space that has a name or picture of its own, or anything from Discord, `identity` in `options` starts off.
When something was copied from this server before, `options` in `GET /discord-import` holds what to choose at first: the channels copied before, and neither the name and picture nor the rights of everyone.
`is_new` marks channels that were not there then.
Discord hands out about 100 messages a second for each channel and reads channels side by side, so the largest chosen channel decides how long it takes.
A channel with `history_hidden` is copied only for those who read its history on Discord, because others see it there but not what was said before. Mark it in the list and say so before Start.
In a Space nobody else uses yet, the first copy gives everyone the rights they have on Discord. In a Space that is in use they stay as they are, unless `everyone_rights` is on; offer it as a switch, off by default. Rights with power over others are never among them.
A good line below the list is the largest number divided by 100, as time.

`private_threads` of a channel says how many private threads it has, open and archived; it is missing while they are counted, and for channels that cannot have any.
`private_threads_fit` in `GET /discord-import` says how many of them fit into this Space, those copied before included.
When the chosen channels have more than that together, say before Start: "This server has 6,200 private threads and 4,000 fit. The ones that rested longest stay on Discord. The report names the channels."
When a number is missing, say that a Space takes at most 4000 and that the report names what stays.
Private threads are seen by their members and by whoever manages channels here. Say that beside the switch.

Before a later copy, one sentence belongs in the summary: "Names, topics, the order of channels, permissions, roles and removed pins stay as they are here, because you may have changed them."

Options worth a switch, all on by default: name and picture of the server, files, pictures of people, private threads.
`optimize_files` is a choice under files, Original or Compressed, and off by default.
An older server does not name it in its options, and the row is left out there.
A report with `smaller_pictures` above 0 says "1,204 images compressed, 1.3 GB saved."
`check` belongs behind "Advanced".
In a first copy `counts` is enough, and `full` reads everything twice.
In a later copy `counts` reads everything that is here again, so that no edit is missed; `quick` is much faster and misses edits of older messages. Say so, and offer it only there.

## While it runs

- `messages_expected` comes from Discord and is not exact, so a bar can stand at 99 or pass 100. Stop it at 100.
- A later copy brings little that is new, so its bar goes by `messages_checked` of `messages_to_check`: "Compared 40,000 of 1,200,000 messages". Both are 0 in a first copy.
- `seconds_left` is for the messages alone and is missing until there is a speed.
- `files_seconds_left` is until messages and files are all here. It is null until twenty files have come in a minute or more, or a few in five minutes, so say then that files may take longer. While files keep up with the messages it is the same as `seconds_left`. Never show `seconds_left` as the time of the whole copy.
- `now` holds up to three channels that are being read, with the day each has reached, and `recent` the last eight things that were finished. Both are in the server's memory: a pause empties `now`, a restart empties both, and the counts stay. Channels, people and emoji are looked at once more after a pause, which is not told as finished again.
- Skip a `kind` in `recent` that you do not know, and expect a `name` to be null: private threads are never named.
- `waiting_for` is `away` or `busy` once Discord has let the copy wait for ten seconds. Say that it goes on by itself; without that a page of still numbers looks broken.
- The owner gets a push when a copy is done, failed, or paused by itself.
- Everybody can use the Space meanwhile. New messages take their place after the history.
- A channel that is being copied fills from newest to oldest. A client that reaches the oldest message so far believes that the channel begins there, because the page is shorter than it asked for. `GET /channels/{channelId}/history-copy` answers `is_copying: true` until that channel or thread is filled, to everybody who sees it, so the client can show "History is still being copied" there. The word `history_copy` in the `capabilities` of `GET /version` says that the server has it.
- It pauses when the Message Content Intent is switched off meanwhile, because every message would come empty. `problem` says so; Continue after it is on again, nothing is lost.
- It pauses at its end when Discord shows nothing in channels that held three quarters or more of everything copied. `problem` says how many. Offer Continue, which looks again, and Cancel, which keeps everything. If it is still so after Continue, the copy ends as usual, with a question for each of those channels.
- It also pauses when the live line to Discord is down for five minutes, because the owner could not stop the copy meanwhile. Continue works once Discord is back.
- It also pauses when all messages are read and Discord refuses twenty times in a row to hand out files. Continue goes on with those that are missing.
- A copy that waits, is ready or is paused holds the bot's token. After 14 days in which nothing happens it ends as `failed`, the token is deleted and what was copied stays. A new import asks for the token again.
- A short fault of the server itself is tried again without a word. It pauses with a `problem` when that does not help, or when the disk is nearly full; Continue resumes where it stopped.
- Files arrive after their messages. A client that has the message open sees them after it loads the channel again.

## The report

Show the one of `last_copy`, the last copy with a report whose server is still here; it is null while a copy goes on.
Without any report it is the last copy that brought messages.
`import` can be a newer one that was cancelled or failed; say that in one line.
`people` counts those of this server only.

`differences` is a list of kind, subject, detail and count. Group it by `kind`:

| Kind | Meaning |
| --- | --- |
| `no_access`, `not_read` | The bot was not allowed to read this. Worth a second import after the right is given. |
| `channel_left_out`, `file_missing`, `emoji_left_out`, `sticker_left_out`, `sound_left_out`, `thread_unplaced`, `count` | Something is not here. |
| `emoji_copied`, `sounds_copied` | `count` emoji or sounds of the server are here. Nothing to do. |
| `stickers_as_emoji` | `count` stickers of the server are custom emoji here. Nothing to do. |
| `emoji_limit_raised` | The Space's limit on custom emoji was too low and is higher now; `detail` says "from 300 to 528". There is no room for another one. |
| `private_threads_left_out` | `count` private threads of this channel stayed on Discord, because they were not wanted or there was no place for them. |
| `thread_members` | Discord did not say who is in `count` private threads. New ones are seen only by whoever manages channels, and those copied before got nothing new. |
| `not_compared` | The number of messages could not be compared with Discord's, because some private threads of the channel are not here. |
| `kept_as_here` | A later copy: what it does not change. |
| `lost` | `count` messages Discord showed while the copy caught up are not here. The text says whether a second reading did not bring them or Discord refused it. |
| `id_taken` | `count` messages of this channel were passed over, because messages in other channels here have their ids. The text names the first ten by their number on Discord. |
| `no_room` | `count` messages of this channel are missing, because there was no place left between the messages around them. |
| `thread_hidden` | These threads are copied, but nobody sees them, administrators neither, because no message leads to them. A later copy that includes their channel puts that right. |
| `history_hidden` | Somebody sees this channel on Discord but not its history, so they do not see it here until an administrator opens it. |
| `closed_on_discord` | Nothing new was copied, because fewer people may read it on Discord than here. After an administrator changes who sees it here, the next copy goes on. |
| `many_gone` | Discord shows nothing in a channel of which many messages are here. None was deleted; see Questions. |
| `nearly_all_gone` | Discord showed nothing in nearly every channel, also when the copy looked again. Every one of those channels is a question, also the small ones, and nothing was deleted. |
| `channel_gone` | A channel or thread was deleted on Discord and is still here; see Questions. |
| `starting_channel` | The unused `#general` this Space began with was removed. Nothing to do. |
| `starting_section` | The empty "Text" or "Voice" section this Space began with was removed. Nothing to do. |
| `everyone_held_back`, `everyone_kept` | What everyone may do on Discord and not here. |
| `rule_rights` | Rights over others that a channel's rules gave to everyone, to one person, or to a role that members here already have. They were left out. |
| `repaired` | `count` messages the first reading missed and a second one added. Nothing to do; what it could not fix is `no_room`, `lost` or `count`. |
| `emptied` | `count` messages of this channel were removed here, because Discord shows nothing in it any more. |
| `role_rights`, `role_rules`, `managed_role`, `age_restricted` | Rights that differ. The administrator should read these before inviting people. |
| `announcement`, `stage`, `forum`, `name_cut`, `topic_cut`, `time_moved`, `emoji_renamed`, `sticker_renamed`, `sound_renamed`, `reply_without_original`, `same_file_twice`, `avatars`, `picture`, `bans` | Looks different from Discord. |
| `kept_only` | Kept but shown nowhere. |
| `file_descriptions` | `count` files have a description on Discord that is not shown here. |
| `bot_buttons` | `count` buttons and menus need the bot that sent them. Buttons that are links work. |
| `poll_emoji` | `count` answers of polls had an emoji of the server, which is missing beside them. |
| `reaction_emoji` | `count` reactions used an emoji that is not here. |
| `moving_stickers` | `count` animated stickers have no picture. |
| `card_parts` | `count` cards of bots lack their small pictures or a video. |
| `command_use` | `count` answers of bots do not say who used the command. |
| `activity_invites` | `count` invitations to an activity. |
| `unknown_parts` | `count` messages have something this version does not know. It is kept; what Discord calls it is not sent. |

The subject of the last nine is always `messages`.
`emoji_renamed`, `sticker_renamed` and `sound_renamed` have the name here in `detail` and nothing else.
What the report says of emoji, stickers and sounds is how things are now: the server goes on asking Discord for those that did not come, so their names can leave the report later.

Unknown kinds may come later; show subject and detail.

## Questions

`gone` in `GET /discord-import` lists channels that Discord has nothing of any more, the largest first.
It is there after the copy ended as well, until somebody answers.
Emptied channels are named at the end of a copy only. When more than a hundred messages are missing in all of them together, each is a question, also one with a single message. When nearly everything is missing the copy first pauses, see above. When Discord shows nothing the second time either, each of those channels is a question as well, however little is in it.

- With `is_deleted` the channel or thread itself is gone on Discord: "#name was deleted on Discord. Delete the copy too?"
- Without it the channel is only empty there: "Discord shows no messages in #name any more. Delete these 1,204 here?"
- Two buttons, Delete and Keep, which send `POST /discord-import/gone/{channel_id}` with `question` from the entry and `delete` true or false. A 409 means that this is not the open question any more: load the list again and show what is there now. Delete needs a confirmation. It is final unless Discord shows the messages again; then the next copy brings them back.
- `is_deleting` means that somebody chose Delete and it goes on; show that instead of the buttons. The entry leaves the list when it is done.
- What members wrote here stays, and the channel with it. Say so before Delete.
- An answer is asked for once. After Keep, neither the report nor the list names it again unless more is gone later. Say beside Keep: "Everything said there until now stays here, also what is deleted on Discord later."

## People

- `is_imported` on a profile draws the mark of the place it was copied from. The mark is built. The profile card should offer no direct message, call or moderation, because nobody is behind the account.
- `GET /imported-people?q=` finds somebody by a part of the name, for a filter such as "from". It finds only people with a message here, also when the caller cannot read that message, as the member list does; whoever can view no channel gets an empty list. It takes at most 100 characters (400 for more) and may know a new name half a minute late. The member list leaves these people out. While their names are hidden it is empty.
- A person claims their messages by linking Discord in their account settings. Say so on the profile card of an imported person, and on the screen for linked accounts.
- Somebody who cannot link gets a code from an administrator: `POST /discord-import/people/{user_id}/claim-code` with their password. The member looks at it with `POST /me/discord-claim/preview` and uses it with `POST /me/discord-claim`. `capabilities` in `GET /version` holds `discord_claim_codes`. A code lasts three days, ends when a new one is made for the same person, stops working when a role it gives is moved above whoever made it, and a member has eight tries for both, then one every five minutes.
- The screen that makes a code says before it: "Whoever uses this code gets every message of this person for good. It cannot be taken back once it is used."
- Roles that hold power over others are not handed over by linking or by a code; an administrator gives them by hand. `held_back` lists the members and the roles they still miss for the owner, and gets shorter by itself when a role is given.
- `PUT /discord-import/names` with `shown: false` shows everybody who has no account here as "Discord member" without a picture, and their account name says nothing either. Names inside the text of messages stay, as words that lead to nobody. Offer it while `copied.has_people` is true.
- `DELETE /discord-import/people/{user_id}` is for somebody who wants their words removed without having an account here. It deletes their messages for good, and a later import does not bring them back. It needs a confirmation.

## Removing a copy

Offer it to the owner of the Space while `copied` is not null.
`copied` names the last server of which something is here, whatever became of a newer import, and its `guild_name` is what has to be typed.
The server refuses while an import is not over, so say that then. `POST /discord-import/removal` takes `guild_name`, which the owner types.
Say before it what goes and what stays; the table is in `mapping.md` under "Removing a copy".
While `removal.finished_at` is missing it goes on: show the counts and no way to begin a new copy, which the server would refuse.
Afterwards `kept` names what stayed because members use it.
