<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0175 - The way into a Space says that each Space has its own account

Status: accepted, 2026-12-30.
Builds on decisions 0130, 0161 and 0174.

## The ask

The owner, with a picture of the reset code window: "shit ui, users are also confused why they need to make a new account on a different space, so perhaps our future UX will help".

People with an account in one Space were invited to another, the sign-in failed, and "Forgot password?" looked like the way in.

## Decision

A first contact is a Space this device has met and never signed in to.
The mark is saved beside the pinned identity, so it survives a reload.
The first sign-in replaces it with a "signed in here" mark, which also covers a Space that never gets a key pinned.
The answer belongs to one address: typing another into the form looks it up again.

At a first contact:

- One line under the title, before anything is typed, says that each Space needs its own account.
- Creating an account is a button as wide as the one for signing in.
- A refused password, or "Forgot password?", first names the likely reason and offers creating an account. Resetting stays one press away.
- A password typed to sign in is emptied when the form turns into the one for creating an account, so the password of another Space is not sent to this one as a new one.

With exactly one other Space signed in, its profile is chosen already in the "Start from" field, with its username filled in.
That field is one dropdown (desktop-vs-mobile rule 2) offering "New profile" first and then one row for each Space, so the choices never stand open on the page.
The way on under a refused password is then worded "Join as" too.
On the first screen "Join as" is the second button, not the main one: the main button belongs to the two fields above it (decision 0130), so joining as the same person is not the first offer there.
With several, or a name the app does not hold, nothing is chosen.
Nothing is chosen either when the step was opened by a name with no account, which may be a typo by somebody returning.
A name that is taken while creating asks for another name at a first contact, and does not suggest signing in.
The password is always typed, and nothing tells the new Space where the profile came from.

The reset code window says what it needs in one line, and what it does above the button.
It uses the adaptive sheet (desktop-vs-mobile rule 4), and field errors stay under their fields (errors-and-status rule 1).

## Alternatives not taken

- One account for every Space: a much larger change, and not part of this.
- A boxed card around the way on: field errors are not boxed.
- A label on the address, a page for the invite and a "Change" menu: more to read for the same answer.

## What it costs

- Somebody who presses "Continue" first types the password twice.
- A typed name that belongs to somebody in this Space still sends the typed password there to be checked.
- It is still one account for each Space.

## Left for later

- Keeping an invite across a reload.
- The word "server" in some errors and in the invite windows.
- A line on the invite page.
