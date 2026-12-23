<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0154 - Bots can start private threads

Status: accepted; decided by the project lead for now, open for the owner to change
Date: 2026-12-23

## Context

Ticket bots written for discord open a private thread for whoever asks for help.
Starting one here took Manage Channels and Manage Roles, which is far more than such a bot asks for.

## Decision

- A bot needs to see the channel and Send Messages there to start a private thread.
  People still need Manage Channels and Manage Roles as well, until the app has a place for starting one.
- Whoever manages channels in the channel sees every private thread in it, and a thread gives nobody a right they lack in that channel.
- The number is bounded: 250 open ones for one account, 500 in a channel, 2000 in the server, and 5000 of them all together.
  Starting is limited to 20 at once and then ten a minute.
- A private thread goes with the channel it belongs to.

## Consequences

- A ticket bot works without a large right.
- A bot can fill a channel list with threads, up to the bounds above.
- A busy ticket server can reach 5000 after a year or two, and then has to delete some.
