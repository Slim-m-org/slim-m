<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0166 - One sign-in portal proves who somebody is on Discord or Slack

Status: accepted, 2026-12-26, built and off.
No portal runs anywhere yet: switching it on is the owner's step.
Adds to [0164](0164-linking-slack.md), which knows only an application of a server's own.
What Slack is asked for has changed since: see [0169](0169-slack-names.md).

## The question

Members make copied messages theirs by linking the Discord or Slack account that wrote them.
For that, whoever runs a server had to register an application at Discord or Slack first, which many never do.

## Decision

A small service, the portal (`crates/slimm-portal`), holds one official application at Discord and one at Slack, for every server that asks for it.
Its purpose is proving who somebody is: it confirms that a Discord or Slack account is yours, so that your own old messages can be put under your name.
It cannot read or send messages, and it stores nothing about anybody.
Each service has a switch of its own, so one can be taken out without touching the other.
A server uses the portal only when its operator sets `SLIMM_LINK_PORTAL` and `SLIMM_PUBLIC_ADDRESS`, and an application of the server's own goes first, for each service by itself.

### The way of a link

1. The member taps Link. Their server makes a `state`, good once and for ten minutes, and sends the browser to the portal with its own address, the `state` and a `challenge`.
2. The portal shows the address of the server and what it will learn. Nothing goes on without a tap.
3. Discord asks the person with the `identify` scope alone, Slack with `openid` alone, and answers the portal.
4. The portal reads the id (with the names at Discord, with the workspace at Slack), drops the token, and has the browser post a form with a signed proof to `/links/portal/callback` on the address it showed. No address has an id or a name in it, so neither has the history of the browser or the log of a proxy.
5. The server checks the proof and goes on as with its own application: a page with a code that only the app of the member who began can use.

### What a proof is

A token signed with Ed25519: the portal, the server it is for, the service, the person, the `state` and `challenge` of the visit, two minutes of life, and the name of the key.
The `challenge` is a hash of a value that the server derives from the `state` with a key of its own, so a proof fits the visit it was made for and no other.
The server takes only this kind of token, from its portal, for its own configured address, and deletes the `state` with the first use.

| Attempt | What stops it |
| --- | --- |
| A server says it is another one | The answer goes to a fixed path on the address that was shown |
| A proof is taken to another server | It names the server it is for |
| A proof is used again | Its `state` is gone |
| A proof of one service is used for the other | It names its service, and the two kinds of id are not alike |
| Somebody else reads a proof and is quicker | They get a code that only the member who began can use |
| Somebody begins and sends another person to the portal | The portal names the server, the page after it names the account that gets the link, and the code stays with the person who was sent |
| An address that looks like another | Other letters are shown in their ASCII form, the part somebody had to register is in bold, and no name a server gives itself is shown |
| Another site drives the portal | The visit is sealed, tied to a cookie of this browser, and no page can be framed |

A server does learn the real id of whoever says yes, because that id finds their messages.

### Its own service, in Rust

Not in the push relay, which holds other secrets and talks to servers with a key, while this one talks to anybody's browser.
Rust and not Go, because everything it needs is in this repository already: the libraries, the look of the pages, the made-up Discord and Slack, and a server that can be tested against the real portal.

### What it keeps

Nothing on disk.
A token lives for one request.
Calls are counted per visitor in memory, under a hash of their address, for about a minute.
The log has counts every ten minutes and a line for each failure of a service, and never an id, a name, an address of a server or of a person.
A server notes when the portal vouched for a member, for a year, so that its operator can look at the links made since a day (`slimm-server portal-links`).

### When it is away

Link says that the sign-in does not answer.
The portal publishes which services it offers, and a server asks for that every ten minutes, so a service that was taken out is no longer offered in the app.
Somebody who still arrives there reads that it is not available and that "This was me" works without it.
What was linked stays.

## Consequences

- Whoever holds the signing key can be anybody towards every server that uses the portal. It runs alone, and few people reach it.
- Discord or Slack can switch the official application off for everybody at once. The other service, servers with an application of their own, "This was me" and codes are not touched.
- The portal does see, for a moment, that a person belongs to a server. The privacy page has to say so.

[portal.md](../portal.md) is for whoever runs it.
