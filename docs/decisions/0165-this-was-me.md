<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0165 - "This was me": a request that waits for an administrator

Status: accepted, 2026-12-26.

## The question

Linking an account claims old messages without anybody's help, but only where the server offers it and the person still has that account.
Everybody else needed a claim code, and with it an administrator who is there at the same time.

## Decision

A member says of a copied person "This was me".
The request waits, and any administrator answers it with one tap, today or in a month.
This holds for copies from Discord and from Slack.

The app names the ways in one order: link, "This was me", code.
Nobody is told to ask an administrator while there is a way that needs none.

### Only a person can say yes

No request comes to be by itself, however long it waits.
A yes is the same step as using a code (`vouch` in `claim_codes.rs`) and makes the same checks at that moment: the person is still unclaimed, not banned and not erased, the member is still here and nobody else from there.
It also needs the rank a code needs, above every role the copied person brings.
A no needs only an administrator.
No password is asked for, because the owner wants one tap; a code asks for one because it leaves the app.

### What each side learns

The administrator sees who asks, since when they are a member, whom they ask for with how many messages, and whether others ask for the same person.
The member sees that it waits, can take it back, and reads the answer in the app.
Asking for somebody who cannot be claimed gets one answer whatever the reason, so nobody finds out who was banned or erased.
A yes to one ends the requests of the others for that person.

### How administrators hear of it

Through the alerts they have already (`AlertKind::ClaimRequests`), with the push, banner and mute of those.
It carries a number and no names, only administrators get it, and its end is not announced.

### Limits

One request waits per member, and three can be made in a day, taken back or not.

## Consequences

- An administrator can be fooled by somebody who asks for a person they were not. The card says so, and the audit log has who asked and who said yes. As with a code, a claim cannot be undone.
- Each request is a row of `imported_claim_requests`, kept until the member has seen the answer.
