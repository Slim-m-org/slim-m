<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0162 - Only a server that says so ends a sign-in

Status: accepted, 2026-12-25.
Replaces the "any 401 to a refresh signs out" rule that 0024 describes, and changes two sentences of 0141.

## The report

An owner was signed out of their own server after its computer restarted, although the sign-in was still valid.
The server log showed no refused refresh.

Driven against a real server with a proxy that misbehaves, the client signed out on:

- a 401 page, HTML or JSON, from something in front of the server while it was starting,
- a server that came up on an older or an empty database, also once the right one was back,
- a server clock that was wrong by weeks,
- the app being killed between receiving a new token and storing it, when another request had used the new one,
- a failed write of a new token, at the next start.

It already stayed signed in through restarts, 502, 503 and 504 answers, web pages with any other status, and a refresh whose answer was lost.

## Decision

### The refusal says why

`/auth/refresh` still answers 401 "invalid credentials", now with a code.

| Code | Meaning | The client |
|---|---|---|
| `session_signed_out` | removed device, changed password, ended by an admin | signs out |
| `session_reused` | a replaced token came back, the family is revoked | signs out |
| `account_deleted` | the account is gone | signs out |
| `session_expired` | unused for 30 days | signs out, unless its own record says the sign-in was renewed in the last week: then a clock is wrong |
| `session_unknown` | this database never issued it, or has swept it | keeps the sign-in |
| `session_cookie_missing` | no cookie, or another account's | keeps the sign-in |

A server from before the codes sends the text alone, and that still signs out.
Any other 401 keeps the sign-in.

`session_unknown` and `session_cookie_missing` keep it for 30 days from its last renewal and then sign out as expired.
By then the browser has dropped the cookie and later the server has swept the token, so neither can say "expired" any more, and what the device stored must not stay readable for ever.
A browser tab that is told its cookie is missing also looks at the shared stored sign-in first: when that is gone too, another tab signed out.

The code tells a thief nothing useful: it is only given to somebody who already holds the token, and the token no longer works.

A kept sign-in that is refused is shown as such in the channel list, with "Sign in again" beside it.
The client asks again after 15 seconds at the earliest, so an app full of requests does not run into the rate limit.

The cookie of a browser stays for `session_unknown` and `session_expired`, because the same cookie may be good again.
The two refusals about cookies used to leave no line in the server log and now do.

### A new token is stored before it is used

The server retires the old refresh token when the access token issued beside the new one is first used, not when the new one is issued.
So an old token stays good for a client that never got the answer.
The client broke its half of that by using the new token while it was still being written.
It now writes first, for five seconds at most, and only then lets a request use the new pair.

This is why there is no grace rule for a lost answer: none is needed, and reuse detection is as strict as before.
A token that comes back after its successor was used still ends the family, for the thief and the owner alike.

### A failed write is repeated

The stored sign-in used to be deleted when a newer one could not be saved.
It is now left alone, and the newest pair is written again after 5 seconds and then ever less often until it lands.
If the app is closed for good before that, the next start presents a retired token and is signed out as reused.
Not using the new pair until the disk has room would avoid that, at the price of an app that does not work at all on a full disk.

On Linux the secrets file is flushed again after it is renamed, so a power loss does not bring the old one back.

### A sign-out that is right explains itself

The sign-in screen gives the reason in one sentence and fills in the username, also after a restart.
Both are kept in the preferences of the device; Sign Out and a deleted account forget the username.
Sign Out counts as the person's own end whatever the server answers meanwhile, and another tab of the browser does not show the name either.

An end the person did not ask for keeps their drafts and unsent messages in the local store, with its owner's id.
Anybody else who signs in there clears them first, as before.
Channels and messages that the server has are still removed at once.
Settings were never touched by a sign-out.

## Not covered

- Two separate processes that share one stored token look exactly like a thief, and both are signed out.
  The desktop app runs once, browser tabs share a lock, and no background process refreshes, so this takes a copied profile.
- The key stores of Android and Windows delete an entry they cannot decrypt, inside the plugin.
  Android has an option against it (`resetOnError`), but then a key that is lost for good fails every read and write until a reinstall.
  Windows has none.
