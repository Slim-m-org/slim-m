# 0036 - The security check shows on first join only

Status: superseded in part by 0112 (the first-connect screen is gone; a changed key still stops)
Date: 2026-09-28

## The ask

The 2026-09-16 signup audit flagged the hex SECURITY CHECK screen as possible friction on every invite join.
The owner decided on 2026-09-28: show it only the first time a device joins a given server (trust on first use).
A later join to the same server with the same key skips it.
A changed key for a known server must still stop the flow, as a warning.

## What the code does

`confirmServerIdentity` (`client/packages/app/lib/src/features/auth/widgets/server_identity_confirmation.dart`) is the one path every entry point uses: invite, manual address, official server and sign-in.
It pins the server's public key under `server_identity:<origin>` in the existing key store.

- No pin yet: `ServerFingerprintStep` ("Confirm this server").
  Confirming pins the key, cancelling pins nothing.
- Pin matches: no screen.
- Pin differs: `ServerIdentityChangedStep`, headed "This server's identity changed" in the danger colour with a warning callout.
  The button that re-pins the new key stays disabled until an explicit acknowledgement checkbox is ticked, so it cannot be tapped through.
- Unreachable: not blocked here.
- Reports no identity while nothing is pinned for the address: not blocked here.
- Reports no identity while a key is pinned: treated as a change, with the same warning.
  The real server always reports one, so a missing identity on a pinned address is not an old server.
  Continuing keeps the old pin.
- The compiled-in official server pins silently on first connect, and a later mismatch still stops.

This behaviour predates the decision; the audit's premise that the screen fires on every invite join was wrong for any device that had joined the server before.
The decision confirms it as intended and adds tests that pin it down on the invite path (`client/packages/app/test/features/auth/invite_join_tofu_test.dart`).

## Web and cleared storage

The pin lives in the platform key store, which is browser storage on web.
If that storage is cleared, the pin is gone and the device is treated as a first join, so the check shows again.
That is the safe direction: losing a pin can only cost an extra screen, never skip one.

## Relaunch

A relaunch of a signed-in session re-probes `/version` behind `ServerIdentityChangeGate`, and again each time sync reaches live.
A key that contradicts the pin shows the same acknowledgement step as sign-in; trusting it re-pins, cancelling ends the session.
An unreachable server, or nothing pinned yet, leaves the session alone.

## The check also gates the connection

Decided by the owner on 2026-11-10: signed-in requests wait for the `/version` identity check, one round trip at launch is accepted, and an unreachable `/version` fails open.
Before this, sync started as soon as the session was restored, so the first connect reached a server whose key had not been checked yet, and sync, push and presence kept running behind the step until Cancel.

- `SlimmApi` takes an optional `TrustGate`, and every call that carries the session awaits it: ordinary requests, byte fetches, downloads, streamed uploads, the diagnostics probes, the token refresh, and the video sources that attach the bearer themselves.
  `trust_gate_test.dart` lists each path, and a source gate fails a new file that reads the tokens without asking the gate.
- `apiProvider` hands each client `ServerIdentityGate.forClient()`.
  The first call waits for that server's identity answer, which is the `/version` read already shared with the client floor, so a matching pin adds no second read.
  After that, the call waits only while a mismatch stands.
- A server with nothing pinned, a `/version` that cannot be read, and a pinned server that answers with the pinned key all let the session through.
- Sync treats a standing mismatch as a stop state: it stops, does not reconnect on a timer, and starts again once the person trusts the key.
  Cancelling ends the session, so nothing restarts.
- The socket is minted by a gated ticket request and opened only after the gate, so none is opened while the step is up.

A reconnect after a drop still reconnects first and re-asks `/version` once it is live again, as before.
A key change seen then stops sync and holds every later call from that point.
Asking before each reconnect would cost a `/version` round trip per attempt and was not part of the decision.
A native video already playing keeps the header it was opened with; only a new open waits.

## Proof of the key and answers that are not slim-m (2026-11-23)

An audit found that a host which copied the real public key out of `/version` passed the pin, and that a pinned address answering `/version` with an error page passed both the gate and sign-in.
The pin now needs a proof, and only no answer at all still fails open.

- The client sends a fresh random challenge to `POST /identity/proof`, and the server signs it with its Ed25519 identity key.
  The client checks the signature against the key it pinned.
- A server older than the route answers 404, and its key is compared alone as before.
  Once an address has proven its key, the client remembers that, and a later answer without a proof counts as a change.
- A pinned address that answers but not with a slim-m `/version` (any error status, a page from something else, an unreadable reply) is a change, shown as "It no longer proves who it is".
  The session gate asks twice more, a few seconds apart, before deciding, so a proxy's error page during a restart does not raise the step.
- Sign-in to a pinned address sends no password unless the address answered: no answer at all fails the sign-in with the connection error.
- For a plain-http server only, a dropped connection now asks `/version` again before the reconnect carries the session, because another network can put a different host at the same private address.
  https servers keep reconnect-first: the certificate already ties the host to its name.

What this still does not stop: an attacker that drops the connection on `/version` or on the challenge gets the same fail-open as an unreachable server during a session, and a relay that forwards everything to the real server proves the real key.

## A server that is away is not a changed one (2026-12-23)

A server stopped behind a proxy that answers 502 raised the warning for a restart, the warning stayed, and backing out of it signed the person out.
This replaces "any error status, a page from something else, an unreadable reply is a change" above.

- Only a slim-m `/version` can raise the warning: another key, no identity, or a failed proof.
- Anything else in its place (any error status but 429 and 503, a web page, an empty or unreadable reply) is no answer.
  Signed-in calls fail as unreachable without being sent, sync shows offline and retries, and each retry asks `/version` again.
  Nothing raises the step and the session is kept.
- After such an answer only a good `/version` with its proof, or a warning and the person's choice, lets calls through again.
  A 429, a 503 or a dropped connection that follows lifts nothing.
- A 5xx to the challenge is treated the same way.
  A web page in reply to it waits only where the key has proven itself before; elsewhere it is a server without the route.
- After three minutes of this the app says "Something other than this Space answers at its address." and offers to look again.
- At sign-in a pinned address that answers this way gets no password and reads as out of reach.
- A proxy that only ever answers these two routes wrongly would otherwise lock people out, so after the three minutes "Continue anyway" sits next to "Look again", and under the sign-in error.
  It opens the warning for a server that presents no identity, and only its trust button carries on; going back changes nothing.
  The choice holds for that address until the app closes, keeps the pin, and a different key still warns.
- A 429, a 503 or a dropped connection with no such answer before it behaves as before.

What the hold protects against: something in the server's place that answers with errors or pages, such as a proxy, a captive portal or another service that took over the address, never receives the session or a password.

What it does not protect against:

- Someone who chooses "Continue anyway", after which whatever answers there receives the session.
- A host that drops the connection, or answers 429 or 503, on the identity check from the start, and serves the other routes (see `docs/OPEN-QUESTIONS.md`).
- The mark is kept in memory, so a relaunch starts without it.
- On https a session already confirmed is only asked again when sync reaches live.
- A relay that forwards everything to the real server, as above.
