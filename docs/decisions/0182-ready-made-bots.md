<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0182 - The app writes the compose file for our own bots

Status: accepted, 2026-12-30.
Builds on [0028](0028-bot-accounts.md); [bots/adding-a-bot.md](../bots/adding-a-bot.md) is the page for whoever runs one.

## The question

Adding one of our bots took a repository, a hand-written compose entry and a guess at its permissions.
Would a marketplace make that easier?

## Decision

There is no marketplace, because nobody outside the team writes bots for slim-m yet.
Under "Ready-made" in Space settings, Modules and bots, Bots, a person picks one of our bots, and the app writes a compose file with the address and token filled in.
slim-m still never runs a bot, and the server knows nothing of the list.

- The list comes with the app as `client/packages/app/assets/bots/catalogue.json`, so opening the page asks no other address.
  `scripts/update-bot-catalogue.py` writes it from the catalogue of slim-bots, and `scripts/lib/test_bot_catalogue.py` checks its shape.
- The bot's permissions are filled in, never more than the person adding it holds, and can be changed before it is made.
- Only settings a bot cannot start without are asked for.
  They go into the file and nowhere else, not to the server either.
- A Space without https, or on localhost, gets a sentence in place of a file, because the bot library would refuse the address.
- For a new token the app asks which bot it is, because a name proves nothing about the program behind it.

## Consequences

The app names a version of the images, so the images are published before the app that names them.
A newer bot needs a newer app, or a changed tag in the file.
