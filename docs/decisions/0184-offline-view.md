# 0184 - What is stored shows at once, offline or not

Status: accepted
Date: 2026-12-31

## The ask

On a bad connection the app stayed on its boot splash, so nothing already stored could be read.

## Decision

A phone's boot splash holds only while the account has nothing stored.
It used to hold until the first catch-up landed or failed, and on a hanging connection neither happens for 45 seconds.

The reasons the splash held are covered elsewhere now.
Stale unread marks update in place when the catch-up lands.
The "Offline" indicator is latched, so it does not flip with the retry loop.

A connect that has not landed after five seconds is shown as offline.
Nothing is given up or retried for it.

With stored data the one notice is "Offline. Showing saved messages.", under the rail's header and under a phone's channel bar.

The saved-messages list is kept in a local table, `saved_copies`, replaced whole by every server answer.
A deleted message and a channel taken away leave it at once, and sign-out empties it.
A blocked author is hidden from it by the same filter as everywhere else.
Removing an entry needs the server, so it is off while the copy is all there is.

The Space's name and the person's own name are kept in preferences for the same reason.

## Not decided here

Only a list that was opened while online is kept; nothing fetches it ahead of need.
Members, settings, search and calls still need the server.
