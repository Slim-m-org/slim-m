<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0168 - A server gets its own push key

Status: accepted, 2026-12-26.

## The question

Phones are woken through a relay, because only the holder of the Apple and Google keys of the store apps can wake those apps.
A self-hosted server needed the relay's address and a key, and nothing said how to get the key.
So in practice nobody who hosted their own Space had phone notifications.

## Decision

New self-hosted servers use the official relay, `https://relay.slim-m.space`, from the start.
`SLIMM_PUSH_RELAY_URL` is the one setting: the address turns push on, blank turns it off.

### An update turns nothing on

The address stands in `deploy/.env.example`, which is copied once when a server is set up.
`docker-compose.yml` keeps a blank default, so a server that has push off and pulls newer files sends nothing to anybody.
`deploy/try.yml`, for trying slim-m on one computer, stays without push.

### The server asks for the key itself

With an address and no `SLIMM_PUSH_RELAY_KEY` the server asks the relay for a key in the background after its start, and push goes on without a restart.
A start never waits for the relay and never fails because of it.
A key in the settings always wins and is never replaced.

The key is stored in `push_relay_keys`, one for each relay address, sealed under the data key.
A data key that does not open it does not keep the server from starting: the server asks for a new one, at once the first time and then at most once a day.

### It asks rarely

- Without an answer, or with 429 or a 5xx: again after 30 seconds, then twice as long each time, up to an hour. `Retry-After` is kept to, up to a day.
- After a no (the relay is full, or something else lives at that address): from an hour up to six.
- After a 401 to a stored key: for a new one, at most once a day. A relay may purge keys that are not used, and this repairs it.

When the next request may go out is stored before each request, so a server that restarts in a loop asks no more often than one that runs.
Up to a quarter is added to each pause by chance, so servers do not all come back at once.

### It does not say who it is

The relay takes a `publicUrl` with the request and uses it only as a label in its own list of keys.
It needs none, so the server sends none.
The relay sees the server's IP address, which device to wake, when, and the kind; the content is sealed to the device.
It keeps each device token next to the server's key with a last-used time, until it is unused for `RELAY_TOKEN_RETENTION_DAYS` (90 by default).

### What people see

`/version` has `push_pending` beside `push_enabled` while the first request is under way.
The sign-in screen says nothing about missing push then, because it is about to be there.
Holders of Manage server get the push relay alert when three tries had no answer, when the relay gives out no keys, and when it refuses the key.
On a machine somebody else runs they do not, because they cannot act on it.

## Consequences

- Every new server depends on one relay run by one person, and tells it when which device is woken. The hosting guide says so, and says how to turn it off.
- A relay of one's own only works with apps one builds and signs oneself.
- A server that already had an address and no key sent nothing before, and now gets a key. Whoever set the address wanted push.
- A server that is killed between the relay's answer and the write of the key leaves an unused key at the relay. The relay can purge those.
