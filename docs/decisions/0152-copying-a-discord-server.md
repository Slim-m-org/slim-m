<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0152 - A discord server is copied by its owner's own bot

Status: accepted
Date: 2026-12-23

## Context

A community does not move if it has to leave its history behind.
Discord hands a server's history to a bot that was invited to it, and to nothing else that its terms allow.

## Decision

Who may start it:

- In the Space, only the Space's owner looks at, starts, pauses, cancels and removes a copy.
- On discord, only the owner of the server agrees to it, with `/move start` and a one-time code that the Space shows.
  Administrators of the discord server cannot (the owner of slim-m, 2026-12-22).
- The bot is one that the person creates themselves in discord's developer portal.
  Its token is deleted here when the copy ends.

What is copied and what is not:

- Channels, categories, roles, rights, emoji, members, bans, files, pins, polls, threads and messages, as [mapping.md](../discord-compat/mapping.md) lists field by field.
- Not copied: private messages, who reacted or voted, earlier versions of edited messages, deleted messages, and channels the bot cannot see.
- Nobody reads more here than on discord.
- Rights with power over others are never given to everyone, and roles that hold them are not handed over by claiming.

Old messages:

- Each discord author becomes an account that cannot sign in.
- A person gets theirs by linking their discord account, or with a claim code.
- A claim code is for somebody who cannot link.
  An administrator hands it out, with their password and a rank above every role it gives.
  It works once, lasts an hour and is stored as a hash.
- A claim by code cannot be undone, so the app shows the name and picture first.

## Consequences

- The owner of the Space and the owner of the discord server both have to take part.
- A copy takes as long as discord allows, about 100 messages a second for each channel.
- A person who never claims keeps their account as it is, out of the member list.
- The copy can be taken out again, and what members wrote here stays.
