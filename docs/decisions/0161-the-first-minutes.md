<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0161 - The first minutes ask for as little as they can

Status: accepted, 2026-12-25.

## The report

The owner asked that the first minutes not scare anybody away.
Walking them as a new owner and as an invited friend showed where they did:

- "Invite a friend" made a link for one person and one day, and said so only in a notice that went away.
  The second friend met "This invite is not available".
- A friend with a link chose, accepted, signed in or up, typed a password twice and then met four setup steps before the conversation.
- A new owner went through four personal steps and up to six about the Space, among them its name, which it could have already, and calls, which it could be without.

## Decision

### An invite link says who it is for

The button opens a sheet with a link already in it.

Changed on 2026-12-29: that button is the one at the top of the member list, and the Space menu entry is gone, because the owner found two of them.
"My invites" stays in the menu.
Opening the sheet copies nothing; copying is a press inside it.
Under the link stands who it lets in and until when, and both can be changed there.

- With `CREATE_INVITE` it starts on everybody for seven days.
- A member of a Space where members may invite starts on one person for a day.
  They may raise it to what the server gives a member, ten people and seven days.

A link is reused only when it still has at least half of the time that was asked for, so an old one is not handed out with an hour left.

### An invite opens on creating an account

Decision 0130 said the form never opens on creating an account because of how it was reached.
It was written about a fresh install, which is as often somebody's second device.
An invite is different evidence: it is given to somebody who is not there yet.

The form shows the Space, its picture and who invites, and "I already have an account" is one tap away.
What 0130 did about second accounts stays: a name that is taken, typed with that account's own password, signs in.

A link that offers a trial account still shows its page first, because there is something to choose.

### The password is typed once

The field can show what was typed.
A second field catches a slip only when the slip is not repeated, and every newcomer pays for it.
A password that is wrong all the same is reset by an admin with a one-time code, as before.

### Warnings are lines in the form

What the server lacks for reporting and blocking, and that the first account becomes the administrator, are said above the fields.
They used to be a dialog after the form had been filled in.
The terms are accepted by joining, said above the button, in place of a checkbox.

### The conversation comes before setup

A new member goes to the landing channel as soon as the channels are there.
The four steps are unchanged and wait on the home, under "Get started".

There is one exception.
Where messages copied from Discord wait for the people who wrote them, the welcome step still opens, because it is what tells a newcomer that their old messages can be theirs.

Changed on 2026-12-27: that is one page of its own now, not a line in the setup ([onboarding.md](../design/onboarding.md#old-messages)).
It asks one question, links the account on the spot and leads into the conversation, and setup waits on the home as for everybody.

### A new owner is asked for one thing at most

That is the name of the Space, and only while it still has the name every Space starts with.
The rest is a short list on the home: invite friends, a picture, a profile, moving from Discord, and all other choices.
The list goes away when the owner hides it, on every device, through the route that used to mark setup as finished.

The server says in `GET /version` whether calls are set up (`voice_enabled`).
Without them neither setup asks about microphones or calls.
A client reads a server too old to say so as having them.

## What it costs

- Somebody who follows an invite on a second device types into a create form.
  They are signed in when both name and password are right, and told the name is taken when the password is not.
- A slip in a new password that nobody looked at locks the account until an admin helps.
- Fewer new members will set a picture on their first day.

## Added 2026-12-30

The button that turns to creating an account now reads "Create an account" at a Space never signed in to, and is as wide as the primary one (decision 0175).
