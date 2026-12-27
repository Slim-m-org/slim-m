<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Running the sign-in portal

The portal confirms that a Discord or Slack account is yours, so that your own old messages can be put under your name on a slim-m server.
It cannot read or send messages, and it stores nothing about anybody.
A server that uses it needs no application of its own at Discord or Slack.
[Decision 0166](decisions/0166-sign-in-portal.md) says why it exists and what it guards against.
Nobody runs one for others yet, and most operators never need this page: a server with its own applications works without it.

## What it needs

- A name of its own with https, for example `id.example.com`, and a proxy in front that brings the certificate.
- An application at Discord, at Slack or at both, each with one redirect address, `https://id.example.com/callback`.
  Discord is asked for `identify` and Slack for `openid profile`, never `email`, and nothing else.
  From Slack's answer the portal takes the two ids, the person's name and the workspace's name ([decision 0169](decisions/0169-slack-names.md)).
  At Slack the application has to be distributed to other workspaces, or only people of its own can sign in.
- No disk, no database. 64 MB of memory are plenty.

| Setting | Default | Meaning |
| --- | --- | --- |
| `PORTAL_ADDRESS` | needed | The portal's own https address, without a path |
| `PORTAL_KEYS` | needed | Signing keys, by commas. The first one signs, all are published |
| `PORTAL_DISCORD` | `off` | `on` offers Discord. At least one of the two services has to be on |
| `PORTAL_DISCORD_CLIENT_ID`, `PORTAL_DISCORD_CLIENT_SECRET` | needed when on | The application at Discord |
| `PORTAL_SLACK` | `off` | `on` offers Slack |
| `PORTAL_SLACK_CLIENT_ID`, `PORTAL_SLACK_CLIENT_SECRET` | needed when on | The application at Slack |
| `PORTAL_TRUSTED_PROXY_HOPS` | `0` | How many proxies in front add to `X-Forwarded-For`. Too low, and everybody shares the limit of one proxy. Too high, and visitors choose the address they are counted by |
| `PORTAL_BLOCKED` | empty | Servers that are turned away, by commas: a host or a whole address. Names below it are turned away as well, and the port does not matter. The portal does not start with an entry it cannot read |
| `PORTAL_PRIVACY_URL` | `https://slim-m.space/privacy` | The privacy page linked under the question |
| `PORTAL_PORT` | `8090` | The port it listens on |

```bash
docker build -f docker/portal.Dockerfile -t slimm-portal .
docker run --rm slimm-portal new-key        # prints one key for PORTAL_KEYS
docker run -d --env-file portal.env --read-only --cap-drop ALL -p 127.0.0.1:8090:8090 slimm-portal
curl http://127.0.0.1:8090/healthz
```

The proxy must not log paths with their query, nor addresses of visitors: the portal does not either.

## What it knows, and for how long

- For the moment of a visit it sees the addresses of the server and of the visitor, and who the person is at Discord or Slack, with their name and, at Slack, the workspace's name. So it does see that this person belongs to that server.
- Nothing of that goes to a disk. The visit itself travels with the browser, sealed, for ten minutes.
- To limit how often somebody asks, it counts calls per visitor in memory, under a hash of their address, and drops the counts after about a minute.
- The log has numbers every ten minutes, and a line for each time Discord or Slack did not answer as expected. Neither says who, from where or for which server.
- The proof goes to the server in the body of a form. No address has an id or a name in it, so neither the browser's history nor the log of a proxy gets one.

## What a server sets

`SLIMM_LINK_PORTAL=https://id.example.com` and `SLIMM_PUBLIC_ADDRESS`, its own https address as members open it.
Neither works alone, and the server does not start with an address the portal would not take: it has to be https, a name with a dot, and no path.
Take the address the browser ends up at, not one that sends people on, for example to `www.`: the portal's form does not come along.
The server asks its own address once at the start and writes a warning when it is sent on.
To see it yourself, `curl -sI https://chat.example.com/links/portal/callback` must not answer with a 301, 302, 307 or 308; 400 is right.
An application of the server's own goes before the portal, for Discord and Slack each by itself.

## Taking one service out

Set `PORTAL_SLACK` or `PORTAL_DISCORD` to `off` and restart.
The other one goes on.
Servers notice within about ten minutes and stop offering it; until then the member reads that it is not available and that "This was me" works without it.

## Changing the key

Servers keep the published keys for a day at most, and ask at most once a minute.
Visits under way are sealed with the first key, so whoever is signing in during a change of it starts again.

1. Print a new key and put it second in `PORTAL_KEYS`. Restart.
2. After two days put it first. Restart. The new key signs, proofs of the old one still count.
3. After another day take the old one out. Restart.

## After a theft

**The signing key.** Take the old key out and the new one in at once.
Servers people are using take over the new list within about ten minutes, and every server within a day.
Links made with the stolen key until then stay, because a server cannot tell them from others.
So tell the people who run servers since when the key may have been out, and they look at the links since that day:

```bash
docker compose exec server /usr/local/bin/slimm-server portal-links 2026-12-31
```

It prints one line for each time the portal vouched for a member: when (UTC), the service, the member, and the account linked now: its name (at Slack the id there) and the id this server knows it by.
`not linked` means that the link was never finished or was removed since.
The list goes back a year.
An account that was deleted since that day is no longer on it, also when whoever used it deleted it.
Ask a member whose line looks wrong; they can remove the link under Settings, Connections.

**The secret of an application at Discord or Slack.** Make a new one there, put it into the settings and restart.
The secret signs no proofs, so links made before are not in doubt.
Look at the return addresses of the application as well, and take out any that is not the portal's.

## Limits

In one minute: ten starts and thirty answers for one IPv4 address or one IPv6 network (/64), and six times that for a whole /48.
They are counted in memory, so each copy of the portal counts for itself.
When Discord or Slack answers that it is asked too often, the portal leaves that service alone for as long as it says, ten minutes at most.
Until then people read that it is busy, and that "This was me" works without it. The other service goes on.
