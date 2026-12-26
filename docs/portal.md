<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Running the sign-in portal

The portal confirms that a Discord or Slack account is yours, so that your own old messages can be put under your name on a slim-m server.
It cannot read or send messages, and it keeps nothing.
A server that uses it needs no application of its own at Discord or Slack.
[Decision 0166](decisions/0166-sign-in-portal.md) says why it exists and what it guards against.
Nobody runs one for others yet, and most operators never need this page: a server with its own applications works without it.

## What it needs

- A name of its own with https, for example `id.example.com`, and a proxy in front that brings the certificate.
- An application at Discord, at Slack or at both, each with one redirect address, `https://id.example.com/callback`.
  Discord is asked for `identify` and Slack for `openid`, and nothing else.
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
| `PORTAL_TRUSTED_PROXY_HOPS` | `0` | How many proxies in front add to `X-Forwarded-For`. Too low, and everybody shares one limit |
| `PORTAL_BLOCKED` | empty | Hosts of servers that are turned away, by commas |
| `PORTAL_PRIVACY_URL` | `https://slim-m.space/privacy` | The privacy page linked under the question |
| `PORTAL_PORT` | `8090` | The port it listens on |

```bash
docker build -f docker/portal.Dockerfile -t slimm-portal .
docker run --rm slimm-portal new-key        # prints one key for PORTAL_KEYS
docker run -d --env-file portal.env --read-only --cap-drop ALL -p 127.0.0.1:8090:8090 slimm-portal
curl http://127.0.0.1:8090/healthz
```

The proxy must not log paths with their query, nor addresses of visitors: the portal does not either.

## What a server sets

`SLIMM_LINK_PORTAL=https://id.example.com` and `SLIMM_PUBLIC_ADDRESS`, its own https address as members open it.
Neither works alone.
An application of the server's own goes before the portal, for Discord and Slack each by itself.

## Taking one service out

Set `PORTAL_SLACK` or `PORTAL_DISCORD` to `off` and restart.
The other one goes on.
Servers notice within about ten minutes and stop offering it; until then the member reads that it is not available and that "This was me" works without it.

## Changing the key

Servers keep the published keys for a day, and ask again at most once a minute for a key they do not know.

Visits under way are sealed with the first key, so whoever is signing in during a change of it starts again.

1. Print a new key and put it second in `PORTAL_KEYS`. Restart.
2. After two days put it first. Restart. The new key signs, proofs of the old one still count.
3. After another day take the old one out. Restart.

After a theft take the old key out and the new one in at once.
Servers that asked today go on trusting the old one until their day is over, or until the first proof with the new key, whichever comes first.

## Limits

In one minute: ten starts and thirty answers for one address, and sixty visits for one server.
They are counted in memory, so each copy of the portal counts for itself.
