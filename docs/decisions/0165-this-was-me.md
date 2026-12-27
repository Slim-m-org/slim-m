<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0165 - "This was me": a request that waits for an administrator

Status: accepted, 2026-12-26.

## The question

Linking an account claims old messages without anybody's help, but only where the server offers it and the person still has that account.
Everybody else needed a claim code, and with it an administrator who is there at the same time.

## Decision

A member says of a copied person "This was me".
The request waits, and any administrator answers it, today or in a month.
This holds for copies from Discord and from Slack.

The app names the ways in one order: link, "This was me", code.
Nobody is told to ask an administrator while there is a way that needs none.

### Only a person can say yes

No request comes to be by itself, however long it waits.
A yes is the same step as using a code (`vouch` in `claim_codes.rs`) and makes the same checks at that moment: the person is still unclaimed, not banned and not erased, the member is still here and nobody else from there.
It also needs the rank a code needs, above every role the copied person brings.
A no needs only an administrator.
No is one tap.
Yes opens one short confirmation that names who gets what: how many messages, that they can delete them for good, and the private channels the copied person was in.
It asks for no password; a code asks for one because it leaves the app.

An administrator who asks for an old account does not confirm it themselves: another one does, or gives them a code.
Where there is only one administrator, they confirm it with their password.
Any administrator can still make a claim code for the same person with their password, which is the older way and stays.
Bots with administrator rights may answer as well, because bots are full members here.

### What each side learns

The administrator sees who asks, by the username, since when they are a member, and whom they ask for with how many messages.
The copied person goes by both names they had there, the shown one and the username, also while names are hidden for everybody else.
The list goes by copied person, those who wait longest first, with how many members ask for each of them; all of it can be loaded, part by part.
The member sees that it waits, can take it back, and reads the answer in the app.
Asking for somebody who cannot be claimed gets one answer whatever the reason, so nobody finds out who was banned or erased.
A yes to one ends the requests of the others for that person.

### How administrators hear of it

Through the alerts they have already (`AlertKind::ClaimRequests`), with the push, banner and mute of those.
It carries a number and no names, only administrators get it, and its end is not announced.

### Limits

One request waits per member, and three can be made in a day, taken back or not.

## Consequences

- An administrator can be fooled by somebody who asks for a person they were not. The confirmation says what they would get, and the audit log has who asked and who said yes. As with a code, a claim cannot be undone.
- Each request is a row of `imported_claim_requests`, kept until the member has seen the answer.
