<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Keeping a copied Space in step with Discord

After a copy the Discord server usually lives on for a while.
With the sync, everything written there also appears in the Space, live.
What is written in the Space stays in the Space, except an answer to somebody on Discord that its author sends there.
How it is built is in [design.md](design.md#the-sync).

## What you need

- A finished copy of the server ([guide.md](guide.md)).
- The bot that copied it, still on the Discord server, or another one of yours. Its token is needed again, because the copy deleted it at its end.
- In the bot's settings at Discord the switches Message Content Intent and Server Members Intent.
- For answers, the bot's right Manage Webhooks. Without it everything still arrives, and nobody can answer.
- The owner of the Discord server, for one command.

Where somebody else hosts the Space and offers it, their bot does it: no token, no command, only a page on which the owner of the Discord server agrees.

## Turning it on

1. The owner of the Space begins it under Space settings, Import and export, and gives the bot's token.
2. The owner of the Discord server types `/move start` with the code that the app shows and agrees.
3. It begins by itself.
   First comes what was written since the copy, without pushes or unread marks.
   10,000 messages take about a minute, and longer with many pictures and files.

## What crosses

| | |
|---|---|
| From Discord | messages, edits, deletes, reactions, pins, threads, new channels, new names |
| To Discord | answers with "Send to Discord" on, their edits and their delete |
| Never | private messages, private threads, rights and rules, reactions and pins from here |

- Whoever linked their Discord account is told of a ping there like of one here, and of an answer to something they wrote.
- Only members who linked their account and are on that server can answer there. The answer has their name and picture of that server, links the message it answers and pings that one person, unless its author switched the ping of the reply off.
- What was copied before the sync began cannot be answered there from here.
- What arrives looks as a copied message does: the same emoji, mentions, pictures of people and webhooks, and files, smaller where the copy made pictures smaller. Files follow their message by a moment.
- A copy that brought only the files that fit does not limit the sync. It brings each new file while there is room.
- A forward stays in the Space, also in an answer.
- A single channel can be set to "only from Discord" or off.
- A channel stops by itself while more people could read it here than there. The status says which.

## When something is wrong

| What you see | What it means |
|---|---|
| "deletes are held back" | More than 300 messages were deleted on Discord within ten minutes. Look what happened there, then let them go or keep the messages. |
| An answer says it did not go | It could not go for an hour, or its author may not write in that channel there. Sending it again is safe. |
| A channel says only "from Discord" | The bot has no Manage Webhooks there, or Discord refused an answer. It is tried again after ten minutes, or as soon as something about the channel or its mode changes. |
| It ended by itself | `/move stop` on Discord, the bot was removed, its token was changed, or the server has a new owner. It says which. Begin again. |
| Discord does not answer | Nothing to do. It goes on by itself and reads what it missed. |

## Pausing and stopping

- Pausing keeps everything. Going on reads what was missed, also after days.
- Stopping is for good: our webhooks and the token are deleted, and all messages stay on both sides.
  Edits and deletes do not cross any more after that.
- Copying again stays possible and leaves out the answers that were sent from here ([mapping.md](mapping.md#copying-again)).

## What it costs

- One open connection to Discord and a handful of requests a minute.
- A little memory while it reads what it missed: under 100 MiB for 10,000 messages.
- A Space without it pays nothing.
- A server that ends while nobody needs it stays awake as long as a sync with an own bot runs, because nobody would wake it for a message on Discord.

## For whoever hosts Spaces for others

A Space with `SLIMM_MOVE_GATE_URL`, `SLIMM_MOVE_GATE_KEY` and `SLIMM_HOST_LINE_URL` offers the host's bot in place of an own one.

- The gate speaks as Discord does and passes on what happens on that one server. The key for it is `sy1.<space>.<word>`; the word is HKDF-SHA256 of the data key with the info `slimm host line v1: sync`, base64url without padding.
- `POST /hosted/sync` on the Space, with the host's own word as `Slimm-Host`, says how the sync stands: `on`, `held`, `ended` or `none`. Saying it twice changes nothing. The Space asks the same at the gate with `GET /hosted/sync` when it starts and while it rests.
- The Space asks the host for the rest on the line of [hosted-move.md](hosted-move.md#the-line): `/sync`, and `/trip` for the sync.
- Only that word begins or ends it. A gate that refuses, is away or starts anew ends nothing.
- `PUT /hosted/sync/people` at the gate has the Discord numbers of the members who linked an account, so that the host can wake a sleeping Space for a ping of theirs.
- The Space sleeps with an open line once everything it heard is stored and nothing waits to go. The number in its last heartbeat says how far it came.
