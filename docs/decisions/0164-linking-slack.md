<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0164 - A linked Slack account proves a person and their workspace

Status: accepted, 2026-12-26.
Off by default: the owner of a server can switch it on with a Slack app of their own, whose terms they accept themselves, or with a [sign-in portal](0166-sign-in-portal.md).
The project decided on one official Slack app for all servers, behind that portal, as for Discord.
Slack can switch that app off, and then linking through it ends for every server at once.
Without either the app does not offer linking, and people from Slack use "This was me" or a code, which need nothing from Slack.
Replaces "No sign-in with Slack" in [0163](0163-moving-from-slack.md).
What is asked of Slack and what a member sees has changed since: see [0169](0169-slack-names.md).

## The question

After a copy from Slack, old messages could only be claimed with a code, which needs an administrator who is there.
After a copy from Discord a member links their account and is done.

## Decision

Members can link Slack the same way, through "Sign in with Slack" (OpenID Connect), where the server has a Slack app configured.
The copy itself still never talks to Slack.

### The least there is to ask for

The scope is `openid` alone.
The answer names the person, their workspace and the visit it belongs to.
The access token that comes with it is dropped, and nothing asks Slack again.
What a member sees of their link is the id Slack knows them by, and nobody else sees the link, because they never chose to show it.

### What is checked

- The state is random, belongs to one member, lasts ten minutes and works once.
- The nonce is a hash of the state, so an answer made for another visit is refused without storing anything more.
- Issuer, audience, expiry and time of issue have to fit, and the two places the person's id stands in have to agree.
- The signature is not checked, because the token comes straight from Slack over TLS, which OpenID Connect Core 3.1.3.7 accepts. A token that travels any other way would need it.
- PKCE is not used. Slack takes it for apps without a secret only, and switching it on cannot be undone.
- The browser's page links nothing. It hands a code to the app, and only the member who began can use it.

### A person is an id and a workspace

Slack promises an id to be unique within its workspace only.
So a link counts for a copied person only if the export states the same workspace, and people whose workspace is not stated, or stated in two ways, are left to an administrator, by "This was me" ([0165](0165-this-was-me.md)) or a code.
Copies made before this kept the workspace as the server they came from, which answers the question for everyone but guests.

### One place knows how it was proven

`http/link_proof.rs` takes a `Proven` identity from the service (`SlackLinks`, `DiscordLinks`).
States, handoffs, the claim, the stored link and the app's screens do not know where the proof came from.
A central service that vouches for many Spaces can take that place later without touching any of them.

## Consequences

- Without a configured app nothing changes: the app does not show Slack, and the other ways work.
- Unlinking withdraws the proof, but messages that moved stay.
- Whoever deletes their account is left out of later copies, as with Discord.
