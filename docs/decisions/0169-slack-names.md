<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0169 - A linked Slack account shows its name and workspace

Status: accepted, 2026-12-27.
Changes what [0164](0164-linking-slack.md) and [0166](0166-sign-in-portal.md) ask Slack for; the rest of both stands.

## The question

A member's linked Slack account showed as an id such as `U0D0901R1GB`.
That does not tell them which account or which workspace they linked.

## Decision

Slack is asked for `openid profile`, never `email`, by the portal and by a server with its own app.

Who somebody is comes from the id token alone, checked as before.
After that the access token is used for one call, `openid.connect.userInfo`, and dropped.
Two things are taken from the answer: the person's name and the workspace's name.
The workspace's name is only in that answer, which is why the call is made.
The picture and whatever else is in it are not read into anything.

The names are extra.
The call has a short time limit, and the answer has to name the same user and workspace ids as the token.
When it fails, is late, is about somebody else or lacks a name, the sign-in goes on without.
Names are cut to 64 characters, and control and invisible characters are removed as for names from Discord.

### Who sees them

Only the member who linked the account, like the Slack id: in their own list of links and in their own data export.
They are not on a profile, in a space export or in anything an administrator is shown.
Removing the link or deleting the account removes them.
Linking again replaces them.

Copied people are still matched by the two ids, never by a name.

### Between versions

The proof of the portal carries `name` and `workspace`, both optional.
A server from before ignores them, and a server that reads them takes a proof without them.
Links made before have no names until they are made again.
