<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0163 - Moving from Slack reads the export file, never the account

Status: accepted, 2026-12-25. "No sign-in with Slack" is replaced by [0164](0164-linking-slack.md).

## The question

A Space can be copied from Discord.
People on Slack asked for the same, without the bots.

## Decision

The owner uploads the official export, the .zip Slack gives a workspace's owners and administrators.
The server reads it and copies it once.
What comes over is listed in [slack-import.md](../slack-import.md).

### Not through Slack's API

- An app of ours would need Slack's approval and falls under API terms we have no need to accept.
- Apps outside Slack's marketplace may read very little history per minute, so a copy would take weeks.
- Tokens taken out of a browser are against the rules and put the owner's account at risk.

The export is the owner's own data, and Slack's agreement tells them to take it along before they leave.

### One copy, two origins

`slimm-slack-reader` implements the `Source` that the copy from Discord reads from, and hands over what it finds in the same shapes.
A second importer would have had its own pause, resume, report, claiming and removal, each with its own faults.
An import carries an `origin`, which picks the words; what differs in behaviour asks whether the source can still change.

### The file is read once, then deleted

A .zip cannot be read by channel and time without going through all of it.
So it is read once into an index on disk, which the copy pages through, and the .zip, with its keys to the workspace's files and its email addresses, is gone before the owner even presses start.
The cost is disk space for the index while the copy lasts.

### Direct messages stay behind

A full export holds them.
They are never copied: a Space's owner is not a party to them, and nobody in them was asked.
There is no switch for it.

### No sign-in with Slack

It would need an app of ours at Slack.
Codes from an administrator do the same job.

## Consequences

- What the plan does not export is missing here, and only the preview can say so.
- Files come from links that Slack can end at any time, so the workspace has to stay until they are fetched.
- The table and route names still say `discord`, because a migration that reached main does not change and older apps ask for those routes.
