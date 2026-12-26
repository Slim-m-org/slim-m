<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0166 - One sign-in portal proves who somebody is on Discord

Status: accepted, 2026-12-26, built and off.
No portal runs anywhere yet: the owner first reads Discord's current developer terms and says yes.

## The question

Members make copied messages theirs by linking their Discord account.
For that, whoever runs a server had to register an application at Discord first, which many never do.

## Decision

A small service, the portal (`crates/slimm-portal`), holds one Discord application for every server that asks for it.
It tells a server who somebody is on Discord, after that person said yes on its page, and keeps nothing.
A server uses it only when its operator sets `SLIMM_LINK_PORTAL` and `SLIMM_PUBLIC_ADDRESS`, and never when it has a Discord application of its own.
Discord only: Slack is not part of it ([0164](0164-linking-slack.md)).

### The way of a link

1. The member taps Link. Their server makes a `state`, good once and for ten minutes, and sends the browser to the portal with its own address, the `state` and a `challenge`.
2. The portal shows the address of the server and what it will learn. Nothing goes on without a tap.
3. Discord asks the person, with the `identify` scope alone, and answers the portal.
4. The portal reads id and names, revokes the token, and sends the browser to `/links/portal/callback` on the address it showed, with a signed proof.
5. The server checks the proof and goes on as with its own application: a page with a code that only the app of the member who began can use.

### What a proof is

A token signed with Ed25519: the portal, the server it is for, the person, the `state` and `challenge` of the visit, two minutes of life, and the name of the key.
The `challenge` is a hash of a value that the server derives from the `state` with a key of its own, so a proof fits the visit it was made for and no other.
The server takes only this kind of token, from its portal, for its own configured address, and deletes the `state` with the first use.

| Attempt | What stops it |
| --- | --- |
| A server says it is another one | The answer goes to a fixed path on the address that was shown |
| A proof is taken to another server | It names the server it is for |
| A proof is used again | Its `state` is gone |
| Somebody else reads a proof and is quicker | They get a code that only the member who began can use |
| Somebody begins and sends another person to the portal | The portal names the server, the page after it names the account that gets the link, and the code stays with the person who was sent |
| An address that looks like another | Other letters are shown in their ASCII form, and no name a server gives itself is shown |
| Another site drives the portal | The visit is sealed, tied to a cookie of this browser, and no page can be framed |

A server does learn the real id of whoever says yes, because that id finds their messages.

### Its own service, in Rust

Not in the push relay, which holds other secrets and talks to servers with a key, while this one talks to anybody's browser.
Rust and not Go, because everything it needs is in this repository already: the libraries, the look of the pages, the made-up Discord, and a server that can be tested against the real portal.

### What it keeps

Nothing on disk.
A token lives for one request.
The log has counts every ten minutes, and never an id, a name, an address of a server or of a person.

### When it is away

Link says that the sign-in does not answer.
What was linked stays, and "This was me" and codes work without it.

## Consequences

- Whoever holds the signing key can be anybody towards every server that uses the portal. It runs alone, and few people reach it.
- Discord can switch the one application off for everybody at once. A server with its own is not touched.
- The portal does see, for a moment, that a person belongs to a server. The privacy page has to say so.

[portal.md](../portal.md) is for whoever runs it.
