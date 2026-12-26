# App Store listing and review

The text and answers used for the App Store Connect record of slim-m, so the next update starts from what was already said.
Nothing secret is in here: the review accounts are in `~/.secrets/slim-m/appreview.json` on the machine that set them up.

## Decisions

- The name stays `slim-m`.
- iPhone only.
- No EU trader status.
- Not distributed in France, which is what keeps export compliance at "no documentation required" (see below).
- Release is manual, so an approved build waits until it is released by hand.
- The review runs against a separate demo server, never the real community.

## Listing text

Name: `slim-m`

Subtitle: `Self-hosted private messaging`

Categories: Social Networking, then Productivity.

Keywords: `self-hosted,messaging app,space,private,chat,voice,community,server,screen share,canvas,group`

Promotional text:

> It's a messaging app where each space runs on its own server, so you pick who hosts your messages. Text channels, voice, screen sharing and a shared canvas, pretty much.

Description:

> slim-m is a messaging app where every community, called a space, runs on its own server.
>
> You pretty much get the server from whoever runs the space. They give you an address and an invite code, you put both into the app, and you're in. The first person to log in on a brand new server becomes its admin.
>
> What's in it:
> - Text channels with replies, threads, reactions, polls, code blocks, gifs and image attachments.
> - Voice channels, with screen sharing from your phone.
> - A shared canvas you can draw and put notes on while you're in a call.
> - Direct messages, mentions, and notifications you can turn down or off.
> - Roles and permissions, plus reporting and blocking, so whoever runs a space can moderate it.
> - Bots and a few small modules that run inside a space.
>
> About your data:
> The app talks to the server you pick. The default one is run by one person, and if you join a different space, whoever runs that space runs that server. There's no ad network, no analytics and no tracking in the app, and the push relay doesn't keep your messages. The app keeps a local copy of your messages on your phone, encrypted, and you can turn on Face ID to open it. You can delete your account from Settings, which purges your profile and sign-ins and leaves your old messages without your name on them.
>
> The source is available under a noncommercial license, so you can run your own server for free. It's a hobby project and probably has rough edges, which is why updates come out pretty often.

Support URL: `https://slim-m.space/support`

Privacy policy URL: `https://slim-m.space/privacy`

The listing for 1.0 and 1.1 still names the old `slim.npc-server.top` addresses, which keep working; Apple only lets them change with the next version.

Copyright: `2026 NC1107`, the same holder as the license.

## App Privacy answers

Everything below is linked to the user, not used for tracking, and used only for app functionality.
The default server is run by the developer, so these count as collected.

| Data type | Why |
| --- | --- |
| Name | The display name. |
| User ID | The account id. |
| Device ID | The push token and the install id. |
| Other user content | Messages, polls, reactions. |
| Photos or videos | Attachments the user sends. |
| Audio data | Voice messages, which are stored recordings (decision 0119), kept until the message is deleted or removed by retention. |

Voice messages made Audio data a collected type (added 2026-11-16, PR #2412); App Store Connect's App Privacy answers have to match this table, and the owner updates them there.
Call audio itself is still never recorded: it passes through the voice server in real time, and when a Space turns transcripts on, the listener holds it in memory only long enough to turn speech into text, which is kept as text.
No analytics, no crash reporting service, no advertising data, no location.
The location usage string exists only because an image picker links Core Location.

## Export compliance

The app uses standard encryption beyond what iOS provides: a SQLite cipher for the local database, the Dart `cryptography` package for sealed push previews, and WebRTC's DTLS-SRTP.
Apple's questions in App Store Connect (App Information, App Encryption Documentation) end in "you don't need to upload any documents" when the answers are standard algorithms and not available in France.
So the app stays out of France, and `ITSAppUsesNonExemptEncryption` stays `false` in `Info.plist`.
Whether the US export rules need anything further is the owner's call, since Apple says it's the developer's responsibility to review them.

## App Review notes

> slim-m connects to a server the user picks, so for review please use the demo server below and not the app's default one.
>
> To sign in: on the sign-in screen, change the Server field to `https://review.slim-m.space`, then sign in with the username and password in the fields above. No invite code is needed.
>
> The demo server has a text channel called general with a few messages from two demo members, Riley and Morgan, a voice channel, and two more text channels.
>
> Report and block: press and hold a message from Riley or Morgan and choose Report message or Block user. You can also open a member's profile and choose Report user.
>
> Voice: tap the voice channel to join. iOS asks for the microphone. You'll be alone in it. Screen sharing starts from the call controls and uses a ReplayKit broadcast extension.
>
> Canvas: in a call, the canvas button opens a shared drawing board.
>
> Account deletion: Settings, then Your data, then Delete account. It's permanent. If you delete the account above, a spare one is `appreview2`, with its password on the last line of these notes.
>
> User-generated content: there's no anonymous sign-up, since every account needs an invite from a space's admins. Every message has Report message and every profile has Report user and Block user. Reports go to the space's admins, who can delete messages, time members out, or remove them, and admin actions are written to an audit log. Admins can also turn on rules for listed words, links, message floods and mention spam through an optional automod bot, and every rule is off until an admin turns it on. The developer can be reached through https://github.com/Slim-m-org/slim-m/issues.
>
> Permissions: the camera is for video in calls, the microphone for voice, the photo library for attaching and saving images, Face ID for the optional app lock, and local network because a space can run on a server on the user's own network. The audio background mode keeps a call going after the app is left.
>
> Push notifications are turned off on the demo server, so none will arrive there.
>
> Spare account: username `appreview2`, password given in App Store Connect only.

## The pages

`deploy/site/` holds the homepage, the start pages, the guides, the privacy policy and the support page, and an nginx config for them.
They are copied by hand to `site/` next to the compose file on the host, with the pages under `site/html/`.
A small nginx container serves `/privacy` and `/support` on the main host, behind Traefik.
How the homepage goes live is described [below](#the-homepage).

```yaml
  slimm-site:
    image: nginx:1.27-alpine
    container_name: slim-m-site
    restart: unless-stopped
    networks:
      - traefik_proxy
    volumes:
      - ./site/nginx.conf:/etc/nginx/conf.d/default.conf:ro
      - ./site/html:/usr/share/nginx/html:ro
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.slimm-site.rule=Host(`slim.${DOMAIN:-npc-server.top}`) && (PathPrefix(`/privacy`) || PathPrefix(`/support`))"
      - "traefik.http.routers.slimm-site.entrypoints=websecure"
      - "traefik.http.routers.slimm-site.tls.certresolver=cloudflare"
      - "traefik.http.services.slimm-site.loadbalancer.server.port=8080"
      - "traefik.docker.network=traefik_proxy"
```

### The homepage

`deploy/site/index.html` is the page for `https://slim-m.space/`, and `deploy/site/home/` has its styles, fonts and pictures.
The privacy and support pages use the same styles, so they need `home/` as well.
The menu, the heads and the style are written by `scripts/build-start-pages.py`, so run it after a change.
`host/` and `move/` are the guides, and `start/` asks what somebody wants to do ([START-PAGES.md](START-PAGES.md)).
The router on the host has to send `/host`, `/move` and `/start` to the site container before the homepage links to them work.
`scripts/lib/test_guide_facts.py` checks their commands, names and numbers against the files in this repo.
It is live.
A change on main does not reach the host by itself, somebody copies it there.

#### Updating the page

The order keeps the page whole for everyone who opens it in between.

1. Copy the new and changed files of `home/` to `site/html/home/`.
   Leave the old ones where they are, since a page somebody has open still asks for them.
2. Copy `privacy/`, `support/`, `host/`, `move/` and `start/` if they changed, and `index.html` last.
   Nothing needs a restart, nginx reads the files from the folder.
3. Only if `nginx.conf` changed, copy it to `site/` and restart the container.
4. Check `/`, `/start/`, `/host/`, `/move/`, `/privacy` and `/support`, and that `/app/` answers as before.
5. Remove the files of `home/` that no page names any more after a few days.

A picture stays cached for a day, so a picture that changed gets a new file name.
Styles and the script have the start of their own hash in their address, and `scripts/lib/test_homepage_facts.py` checks it.

#### The first launch

These steps are done, and stay here for a host that starts over.
The download buttons need a server that has `/get/{system}`, so that release comes first.
The order below keeps every page whole at each step.

1. Copy `home/` to `site/html/`.
   Nothing links to it yet, and nothing needs a restart.
2. Let the site's router answer for `/home/`, `/host`, `/move` and `/start` too, on both host names.
   The App Store listing still names the older one for `/privacy` and `/support`, so it stays:

   ```yaml
      - "traefik.http.routers.slimm-site.rule=(Host(`slim-m.space`) || Host(`slim.${DOMAIN:-npc-server.top}`)) && (PathPrefix(`/home/`) || PathPrefix(`/privacy`) || PathPrefix(`/support`) || PathPrefix(`/host`) || PathPrefix(`/move`) || PathPrefix(`/start`))"
      - "traefik.http.routers.slimm-site.priority=1000"
   ```

   Changed labels need `docker compose up -d` for the service, a restart does not pick them up.
   `/home/site.css` has to answer on both names before the next step.
3. Copy `privacy/`, `support/` and `index.html` to `site/html/`, then `nginx.conf` to `site/`, and restart the container.
   The config comes last because it forbids styles inside a page, and the old pages have theirs there.
4. Add a router for `/` alone, and remove the one that forwards `/` to `/app/` together with its redirect middleware:

   ```yaml
      - "traefik.http.routers.slimm-home.rule=Host(`slim-m.space`) && Path(`/`)"
      - "traefik.http.routers.slimm-home.priority=1000"
      - "traefik.http.routers.slimm-home.entrypoints=websecure"
      - "traefik.http.routers.slimm-home.tls.certresolver=cloudflare"
   ```

`Path` matches `/` alone, so `/app/`, `/invite/`, `/get/` and the API stay with the routers they have.
The server has no route below `/home/`.

Then check on the live site:

- `/`, `/home/site.css`, `/privacy` and `/support` come from nginx.
- `/app/`, `/version`, `/get/windows` and an invite link answer as before.
- `curl -sI https://slim-m.space/` has the `Content-Security-Policy` from `nginx.conf`, and no `Set-Cookie`.
- The page's source has no script. The start pages, the guides, support and privacy have their own from `/home/`.
  Cloudflare can add one of its own, which the policy blocks, but it is better switched off there.

nginx does not send `Strict-Transport-Security`, that is the proxy's business.
To go back, restore the forwarding router and remove `slimm-home`; the rest can stay.
If the old pages are ever put back, the old `nginx.conf` goes back with them.

## The review server

A second server container, `slim-m-review`, runs next to the real one at `https://review.slim-m.space` (it was `slim-review.npc-server.top` until 2026-12-11).
It has its own volume, shares the LiveKit server for voice, and has push, gif search and link previews turned off.
It has no Watchtower label, so it stays on the version it was started with until it is recreated by hand.
The first account registered on it became its admin, and the reviewer and demo accounts were made through invites.
To reset it, stop the container, remove the `slimm_review_data` volume, start it again and register the admin first.

## Before pressing submit

1. A build is attached to version 1.0.
2. Screenshots are uploaded.
3. The age rating and content rights are answered.
4. App Privacy is published.
5. The review contact phone and email are filled in.
6. France is removed from availability.
7. The review server is up and the reviewer account signs in.
