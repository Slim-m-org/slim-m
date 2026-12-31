<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Moving your discord server to slim-m

This is for the owner of a discord server.
You make a bot of your own, the slim-m server reads your community through it, and you end up with a Space that has your channels, roles and history in it.
Your server on discord stays as it is.
The only things the bot adds there are its `/move` command and the private replies to it.

## What you need

- A slim-m server with a Space.
  Only the owner of the Space can start a copy.
  [INSTALL.md](../INSTALL.md) and [self-host-walkthrough.md](../self-host-walkthrough.md) cover setting one up.
  It should be reachable over `https` if you want your bots to connect to it.
- To be the owner of the discord server.
  Being an administrator there is not enough.
  If somebody else owns the Space, they start the copy and you agree to it from discord.
- Enough free disk on the slim-m server for your messages and files.
  The copy pauses when the disk is nearly full.

## Step by step

1. Open discord's developer portal (https://discord.com/developers/applications) and create a new application.
   Its bot is the one that reads your server.
2. On the bot's page, turn on the Message Content intent.
   Without it discord sends empty messages, and the slim-m server refuses the bot.
3. Turn on the Server Members intent too.
   Without it, people who never wrote and the roles of members are missing.
4. Invite the bot to your server as administrator, with the `bot` and `applications.commands` scopes.
   The second one is what lets its `/move` command show up.
   It only copies the channels it can see.
5. Copy the bot's token.
   Treat it like a password.
6. In slim-m, the owner of the Space opens Space settings, then Import and export, then "Import a server".
   Do this while the Space is new: until somebody else joins, "Next steps" offers it too.
   Older apps call it "Move from Discord or Slack".
7. Choose "A Discord server", paste the token and press "Check the bot".
8. The app shows a code and the address of your Space.
   In your discord server, type `/move start` and put the code in the `code` field.
   The code works once, for 15 minutes, and you can make a new one.
9. The bot answers only to you, with the address that will receive the copy.
   Compare it with the one in the app, then press "Copy this server".
10. Back in slim-m, choose the channels and options, and start.
    You can pause and continue, and everybody can keep using the Space meanwhile.
    You can close the app too, the copy goes on without you and slim-m tells you when it is done.
11. When it is done, copy the ready invite into your discord server, and read the report.
    It lists what did not come over and what is different here.
12. Reset the bot's token at discord, or delete the bot if you don't need it any more.
    The slim-m server deletes its copy of the token when the copy ends.

You can stop it at any time with `/move stop` in discord.

## What is copied

- Categories and text, voice, forum, announcement and stage channels.
  Announcement and stage channels become ordinary ones, and a forum becomes a channel with a message and a thread for each post.
- Messages with their files, replies, forwards, pins, polls and threads, private threads included unless you turn that off.
- Reactions and poll votes, as numbers.
- Roles and channel rights.
  Nobody reads more here than they did on discord.
- Custom emoji, stickers and soundboard sounds.
  Stickers become emoji here.
  Nobody is named as the one who added them, so when somebody asks you to take out what is theirs, delete a sound with their voice by hand.
- The name, picture and banner of your server, unless you turn that off.
  A banner the Space has already stays.
- The people, as accounts nobody can sign in to, marked with a small Discord mark until the person claims theirs.
- Bans, so that somebody who was banned on discord cannot claim their old account.

The field by field list is in [mapping.md](mapping.md).

## What is not copied

- Private messages.
  No bot can read them.
- Sign-ins.
  Everybody makes an account here.
- Who reacted and who voted.
- Deleted messages and earlier versions of edited ones.
- Channels the bot cannot see.
- Invites, webhooks, scheduled events, AutoMod rules, onboarding and the welcome screen.
- The age limit on a channel.
  The report names those channels, so you can close them to a role.
- Your bots.
  Their old messages come along, but you add the bots here yourself.

Some things look different.
Role colours are the exact ones.
A name whose colour would be hard to read on somebody's theme is drawn lighter or darker there, as far as it needs.
Channel names are cut at 64 characters and topics at 256.
A right that exists on discord and not here is named in the report.
Rights with power over others are never given to everyone, and you give the roles that hold them by hand.
Old messages notify nobody.
If your discord server notifies for mentions only, the copied channels start that way too.
Anybody can choose differently for themselves.

A new Space begins with an empty #general.
The copy removes it when it brings a text channel everybody sees, unless somebody already used or changed yours.

## How long it takes

Discord decides this, at about 100 messages a second for each channel.
Channels are read side by side, so your largest channel pretty much decides.
The app shows the message counts before you start, and time left while it runs.
Files come on top, and they depend on how many there are.

What was measured so far, on a busy computer against a made-up discord that holds to the same limits:

| Messages | Threads and posts | With files | Time |
| --- | --- | --- | --- |
| about 33,600 | 410 | yes | 116 seconds |
| 334,568, with the server stopped by force 5 times | 4,102 | yes | about 35 minutes |
| the same, into an empty Space | 4,102 | yes | about 25 minutes |

These are made-up messages, so treat them as a rough idea.
Against the real discord only a small test server was copied, with 2,050 messages, where a page of 100 messages took about 0.4 seconds.

Still being measured: servers with millions of messages, real servers with more than 100 channels, and how fast discord really hands out many files.
More in [speed.md](speed.md).

## Copying a second time

You can copy once while everybody is still on discord, and again after they have moved.
The second copy adds what is new, brings edits up to date and removes what was deleted on discord.
It reads everything again, so it takes about as long as the first one for the messages.
Files that are here are not fetched again.
Names, topics, channel order, rights and roles stay as they are here, because you may have changed them.

## What your people do

They join your Space like anybody else, with an invite.
The app then tells them that their old messages are here and offers the ways below on one page.
To get their old messages, they do one of these.

- Link their discord account under Settings, Connections.
  This only works if whoever runs the slim-m server has set up discord linking (the `SLIMM_DISCORD_CLIENT_ID` settings in [OPERATING.md](../OPERATING.md#every-server-setting), or a [sign-in portal](../portal.md)).
- Say "This was me", on the card of their old name or under Settings, Connections, "Claim an old account".
  You or another administrator answer under Space settings, Joining and invites, whenever you have time.
  It never comes to be without an answer.
- Enter a claim code in the same place, "I have a code".
  An administrator opens the profile of the copied person and picks "Code to claim this account...".
  They need their password and a rank above the roles the code gives.
  A code works once and lasts three days.
  A new code for the same person ends the one before.

Claiming cannot be undone.
Roles that hold power over others are not handed over this way, you give them by hand.
Somebody who does not want their words here can ask an administrator to remove them.

## What your bots need

- A bot of its own in slim-m, made under Space settings, Modules and bots, Bots, with the roles it needs.
- The "Discord token" shown when the bot is made.
- Your Space's address, for example `https://chat.example.com`, in place of `https://discord.com`.
  Requests go to `/api/v10` there and live events to `/gateway`.
  It takes an address setting in the bot or a one-line change, and slim-m does not ship a tool that does it for you.

Channels, roles, people and messages that were copied keep their numbers, so ids a bot has saved should keep working.
Not everything discord offers is here.
[operations.md](operations.md) lists it, and the differences.

Bots that play music or listen in calls also need the voice bridge, which is off by default.
[deploy/README.md](../../deploy/README.md#discord-voice-bots-optional-off-by-default) has the steps.

## How to undo it

- While a copy runs, you can cancel it.
  What was copied stays.
- When it is over, the owner of the Space can remove the copy, by typing the name of the discord server.
- Removing takes out the copied messages, files, emoji, the channels and roles nobody used, and the people who did not claim their account.
- It keeps what your members wrote here, messages somebody claimed as theirs, roles a member has, and the name and picture of the Space.
- Nothing on discord changes either way.
  You can remove the bot there when you are done.
