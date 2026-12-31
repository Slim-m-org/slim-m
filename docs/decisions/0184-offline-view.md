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

With stored data the one notice is "Offline. Showing saved messages.", at the foot of the rail, so it moves no row, and under a phone's channel bar.
Time a phone spends asleep does not count toward the five seconds, and each session waits afresh.

The saved-messages list is kept in a local table, `saved_copies`, replaced whole by every server answer.
A deleted message and a channel taken away leave it at once, an edit reaches it, and sign-out empties it.
An answer that lands after a sign-out is not kept.
It is read once quietly after going live, up to 23 seconds later so a server restart is not met by everyone at once.
After that it is read again only when something was saved on this device or the copy is a day old.
A blocked author is hidden from it by the same filter as everywhere else.
Removing an entry needs the server, so it is off while the copy is all there is.

The Space's name and the person's own name are kept in preferences for the same reason.

Looking at stored messages marks nothing read until the server has been asked.
Your own row says offline while there is no connection; the status menu keeps your choice.

## Not decided here

A message saved on another device shows offline here only after the next read of the list.
Members, settings, search and calls still need the server; members and Space settings say so in one line after five seconds.
