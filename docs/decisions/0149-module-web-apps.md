<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0149 - A module can ship a web app: one sandboxed page, with a realtime room, opened inside the app

Status: accepted; being built
Date: 2026-12-16
Extends: 0021 (modules), 0067 (install consent), 0091 (manifest platform sections), 0128 (in-app web views)
Amends: 0007's "nothing is loaded into the client", for a page in a web view's sandbox only

## The ask

The owner, 2026-12-16: "can we make an FPS low poly game module/app for slim-m to test limits of slim apps?", then "we cant just build a web game and just render in app?", then "continue until functionality works on windows/linux with a functional multiplayer fps game within slim, hosted through a single module install in slim space settings".

A wasm module answers requests and draws 2D scenes; it cannot run a game loop on the viewer's machine or pass thirty updates a second.
A web page can do both, and every platform already has a web view.

## The shape

- A module may carry one web app: one self-contained HTML file, pinned by sha256 in the manifest like the wasm, fetched at install and stored by the server.
  One file means no path handling, no archive and a page policy that can refuse every other load.
- The server serves the page under a policy that gives it an opaque origin and lets it reach nothing but this server's realtime socket.
- The server relays small messages between the people who have the same app open in the same channel.
  It never runs or understands them: a page that needs an authority elects one, and the server names the host peer so that everyone agrees.
- The client opens the page full size inside the app. The page never receives a session token, only a one-use ticket.

## Manifest

Add-on API 8. Capability `web.app`, approved by an admin at install like any host capability, and dropped for re-approval when either artifact changes.

```json
"addon_api": 8,
"capabilities": ["web.app"],
"web_app": {
  "title": "Low Poly Arena",
  "permission": "play",
  "max_players": 12,
  "artifact": { "path": "modules/<id>/<version>/app.html", "sha256": "<64 hex>" }
}
```

- `title` at most 40 characters. `permission` is optional and names one of `permissions[].key`. `max_players` is 1 to 32, default 16.
- `artifact.path` follows the wasm path's rules and ends in `app.html`. At most 8 MiB.
- `web_app` without the capability, or the capability without `web_app`, is refused.
- The wasm artifact stays required. A module that also declares an `app` extension point gets its launch message; see "Launching".
- A package file (`module-package/1`) gains an optional `web_artifact` (base64). A manifest with `web_app` is refused without it.
- Consent line: "Open its own page inside the app. The page runs on each member's device, sees the display names of the people playing, can pass messages between them, and can remember settings for each member. It cannot see messages or accounts."

## Routes

All additive, all in `schema/openapi.yaml`.

1. `GET /channels/{channel_id}/web-apps` (member, `VIEW_CHANNEL`):
   `{"apps":[{"module_id","title","max_players","playing":<int>}]}`, only enabled modules whose `web.app` is approved and whose permission the caller holds.
2. `POST /channels/{channel_id}/web-apps/{module_id}/sessions` (same checks, write rate class):
   `{"page_path":"/web-apps/{module_id}/{sha256}","socket_path":"/web-apps/socket","ticket":"<opaque>","expires_at_ms":<int>}`.
   A ticket is random, held in memory as a hash, single use, valid for 120 seconds, and bound to the user, the session, the channel and the module.
   404 for a module without an approved web app, 403 without access, 409 when disabled.
3. `GET /web-apps/{module_id}/{sha256}` (no auth; the page is not secret and a web view has no token):
   the HTML, only when the sha matches the stored one and the module is enabled and approved. Headers below. Cacheable forever (`immutable`).
4. `GET /web-apps/socket` (WebSocket, no auth header; the first frame authenticates).

The client opens `<server><page_path>#t=<ticket>&s=<url-encoded ws url>&theme=dark|light`.
The ticket is in the fragment, so it reaches no log.

### Page headers

```
Content-Type: text/html; charset=utf-8
Content-Security-Policy: sandbox allow-scripts allow-pointer-lock; default-src 'none'; script-src 'unsafe-inline' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; worker-src blob:; connect-src <this request's ws origin>; form-action 'none'; base-uri 'none'; webrtc 'block'
Permissions-Policy: camera=(), microphone=(), geolocation=(), display-capture=(), usb=(), serial=(), hid=(), payment=(), clipboard-read=()
Referrer-Policy: no-referrer
X-Content-Type-Options: nosniff
Cross-Origin-Resource-Policy: cross-origin
Cache-Control: public, max-age=31536000, immutable
```

The ws origin is `wss://<Host>` or, when the request did not arrive over TLS (by the server's existing trusted-proxy rules), `ws://<Host>`.
`Host` is validated as a host with an optional port before it is written into a header.
Browsers do not enforce `webrtc 'block'` yet, so both desktop views turn WebRTC off themselves.
In a browser (the web client, phones, the flatpak) a hostile page could still open a peer connection, which is one more reason an admin has to approve it.
A sandboxed page can also navigate itself to another site, and no policy stops that in a browser tab.
The web client treats a second load of its frame as a failure and removes the frame, which cuts the page off from the player but does not stop one load.
In a browser the page can therefore send what it knows (the ticket, the display names) to a site it chooses, which is the same reason an admin approves it.
No `frame-ancestors`, because the web client of any deployment may frame it.

## The socket

Text frames of JSON, at most 4096 bytes each. The server accepts an `Origin` of `null`.

Client to server:

- `{"t":"hello","v":1,"ticket":"..."}` or `{"t":"hello","v":1,"resume":"..."}`: the first frame, within 10 seconds.
- `{"t":"yield"}` and `{"t":"yield","off":true}`: see the host rules below.
- `{"t":"send","to":"all"|"host"|"<peer>","d":<any JSON>}`: `all` excludes the sender; `host` sent by the host itself comes back to it.
- `{"t":"ping","n":<number>}`.
- `{"t":"load"}` and `{"t":"save","d":<any JSON>}`: see "What a page remembers".

Server to client:

- `{"t":"welcome","v":1,"you":"<peer>","host":"<peer>","room":"<opaque>","max_players":12,"peers":[{"id","name","member"}],"resume":"<token>"}`: `peers` includes you. `member` (added 2026-12-18) is the same for one person at every visit, differs in every module and is not their account id; it is the `by` of the shared store.
- `{"t":"join","peer":{"id","name"}}`, `{"t":"leave","id":"<peer>"}`, `{"t":"host","id":"<peer>"}`.
- `{"t":"msg","from":"<peer>","d":<any>}`.
- `{"t":"pong","n":<number>}`.
- `{"t":"saved","d":<any|null>}` and `{"t":"stored","ok":<bool>}`: the answers to `load` and `save`.
- `{"t":"bye","reason":"<code>"}` then a close: `bad_ticket`, `room_full`, `too_fast`, `too_slow`, `removed`, `module_off`, `replaced`, `going_away`.

Rules:

- A room is one module in one channel, in memory, gone when its last peer leaves.
- A peer id is random per connection; it is never the user id. `name` is the member's display name in this Space.
- The host is the peer that has been in the room longest. When it leaves, the next longest is named with `host`.
- `resume` lets a dropped connection come back within 30 seconds with the same peer id; the others see no leave in that time. If the dropped peer was the host and other connected peers exist, the role moves to the next after a 3 second grace, while the seat still lasts the 30 seconds; a host that resumes inside the grace stays host, and one that resumes after it comes back as a normal peer whose `welcome` names the new host. A lone host that resumes stays host.
- A page that cannot run (a hidden or minimised window stops animation frames) should send `yield` when `document.hidden` becomes true and `{"t":"yield","off":true}` when it is visible again. Any peer may say so, host or not. Whenever the host has yielded and a connected peer that has not is there, by a `yield`, an `off`, a join or a resume, the role moves to the longest-present such peer, announced with `host`; with no such peer nothing changes. A `resume` starts without the mark, so a page still hidden sends it again. A peer that yielded is passed over by every election while any connected peer has not; `off` makes it eligible again without taking the role from a host that has not yielded. All role changes happen under one lock, so every peer hears them in the same order and a `welcome` names the host as of its own place in that order.
- One connection per user per room: a newer one replaces the older (`replaced`).
- Rate per connection: 60 messages a second, burst 120, then `too_fast`. Room fan-out is bounded by `max_players`.
- Each connection has a queue of 256 frames; a peer that cannot keep up is closed with `too_slow` rather than slowing anyone else.
- Access is checked again every 30 seconds and whenever the module changes: losing the channel, the permission, the session or the module closes the connection.
- The server pings at the WebSocket level every 20 seconds and drops a peer silent for 45.
- At most 64 rooms per module, 256 connections per deployment and 4 seats per member across all rooms and modules (a dropped seat counts until its 30 second resume window ends); a fifth seat is refused with `room_full`.

## What a page remembers

Added 2026-12-17: the owner said yes to a game keeping its settings, such as mouse sensitivity, between visits.
The page has an opaque origin, so it has no storage of its own and loses everything when it closes.

- The server keeps one JSON value per member and module, at most 2048 bytes as text, in `web_app_saves`.
  It is opaque to the server and goes back only to that member's own page, on any device and in any channel.
- `load` answers `saved`, with null when nothing is kept. `save` answers `stored`; a null `d` forgets the value.
- `stored` with `ok` false means it did not happen: the value is too large, the server could not do it, or the page asked more than once a second past a burst of 10 (`load` and `save` together).
- A server from before this ignores both frames, so a page that hears no `saved` carries on without.
- The value goes with the module, with the account, and is in the member's data export.

It lives on the server and not in the app because every client already has this socket: the desktop views, the web client and the browser fallback work alike, with no native code in each.

## A store for any page

Added 2026-12-17. The owner: "use the space as a centralized DB, web app handles writes and reads to it", and "make sure this work is generalized and can work for other future developers and we dont have hyper specific code on the slim core for modules".

- `store` frames give a page a key-value store of opaque JSON in `web_app_store`.
  Core knows keys, owners and sizes. It has no notion of a score, a match or a leaderboard, and `scripts/lib/test_core_names_no_web_app.py` keeps the names of first-party apps out of it.
- Every entry belongs to the member whose page wrote it, and only that member's page can change it.
  The private half goes back to its owner only. The shared half can be read by everyone who can open the app, with the writer's display name, whether or not they are online.
- The shared half needs `web_app.shared_data` in the manifest. It is shown at install, is part of the review digest, and adding it makes the approval lapse.
  A module installed on a server from before this keeps sharing off after the upgrade until it is installed again, since nobody approved it.
- An entry has a version. A write may name the version it read, and is refused with the current value when another window wrote first.
  Versions come from the clock, so a key that was deleted and written again does not in practice repeat one.
- Limits: 2048 bytes a value, 64 keys and 64 KiB a member and module, 5 requests a second with a burst of 40 for a member however many pages or connections they have, 50 entries a page of a list.
- A member removed from the Space is left out of lists until let back. Entries go with the account and the module, are in the member's data export, and are cleared by the admin's Clear data button.

A separate table from `module_kv`, because those rows belong to a module and these belong to a person: deletion, export and the limits all go by member.
The server does not check what a page writes about its own member, so a modified page can claim a false score for itself and for nobody else.
Proof would need the match to run on the server, which a page of any kind cannot offer; this is storage, not a referee.

## Opening it in the client

- Web: an `<iframe sandbox="allow-scripts allow-pointer-lock" allow="fullscreen; pointer-lock">`.
- Windows and Linux: a real child view in the window over the page's rectangle, not a captured texture.
  The YouTube player is a texture because it must scroll and clip inside messages; a game needs the keyboard, the mouse lock and the GPU, and it fills a page of its own, so nothing scrolls under it.
  It is separate from the YouTube player and both may exist.
- Where no web view can load (the flatpak, no WebKitGTK, no WebView2) and on phones for now: the page opens in the browser, with the same URL.
- The page is a full-screen route inside the shell with a Flutter header above the native view: back, the title, how many are playing, fullscreen. A voice call carries on.
- The native view hides while any Flutter route, menu or dialog is over it, and closes with its route.
- The view may load only the URL it was opened with: any navigation, new window, download, permission request or external scheme is refused. Pointer lock is the one permission granted.
- The view is private: nothing it stores outlives it.

Native channel `top.npcserver.slimm/web_app`:
`probe -> bool`, `open {url} -> bool`, `bounds {x, y, width, height, pixelRatio}` in logical window pixels, `visible {on}`, `focus`, `release` (the keyboard goes back to Flutter, the view stays), `close`;
and back to Dart `event {"event":"loaded"|"failed"|"crashed"|"left"}`.

A page can offer its own way out.
In a frame it posts `slimm:leave` to its parent; elsewhere it calls `window.close()`, which the native view reports as `left`.
The app then closes the page as its own "Back to chat" button does; an older client ignores both, so the page must say where that button is.

### A page can offer a picture to save

Added 2026-12-18.
The request: "ability to save drawings as collage or individual" in the Inkwell game.
Downloads and pop-ups stay refused, and the sandbox and CSP are unchanged; this is one narrow message instead.

- The page posts `{type: "slimm:save-picture", name, png}`, `png` a base64 string.
  A frame posts it to its parent; a desktop view posts the same object as JSON text (`chrome.webview.postMessage` on Windows, `webkit.messageHandlers.slimm.postMessage` on Linux).
  The channel gains `post {data}` to the page and a `message` event carrying the text.
- The app trusts none of it: only the open frame's own window (a native view hears only the opened page), a PNG signature, at most 8 MB decoded, and the name cut to a short plain `.png` name.
  One prompt is open at a time, later requests are ignored meanwhile, and six a minute is the limit.
- The app's own sheet (a dialog from 600 wide) names the game and the file with a preview. Nothing is written before Save, and saving is the app's existing image save for each platform.
- The page is answered `{type: "slimm:saved", result}`: `asking` the moment the prompt opens, so the page can tell an open prompt from an app too old to answer, then `saved`, `cancelled` or `unavailable`.
  A PNG must start with an IHDR chunk and declare at most 8192 pixels a side and 40 megapixels, so a small file cannot make the preview decode gigabytes. A prompt open when its game screen closes is closed with it. An older app never answers, so the page must cope; a phone opens the browser, where there is no parent and press and hold already saves a picture.

## Launching

- A module with a `web_app` is launched like any `app`: from the composer's apps menu or `/id`, which posts the message that everyone in the channel sees.
  The module's own `app` scene is the message's picture.
- Under that surface the client draws one button, "Play", with how many are playing. It opens the page for that channel.
- An older client shows the scene without the button.

### The message is temporary

Added 2026-12-17.
The owner: "i think it should be a transient message, if i launch the app keep me in it, but when i close out and no one is playing anymore maybe we remove the message after like 10 minutes of nothing".

- Whoever launches the app is taken into it, on the device they launched from and nowhere else; everyone else sees the message and its Play button.
  Closing the app returns to the channel.
  If the page cannot open (no web view, no access, a full room) they stay on the message and the screen says why.
- `GET /modules/apps` carries `web_app: true` for a module with a web page, so the client knows to open it.
- A launch of a module with a web page, while its message in that channel is still up, answers with that message instead of posting a second one.
  Any other app posts each time, as before.
- Ten minutes after the last seat left its room, the server deletes the message through the ordinary delete, so it fans out, leaves a tombstone and frees what it held like any other.
  The delete names no member, so no moderation audit row blames anyone.
- Only a message that launched a module with a web page qualifies, never a message that merely mentions the module.
  A pinned message, one with a reply and one that starts a thread are kept.
- Rooms live in memory, so a seat in its 30 second resume window still counts as someone being there, and after a restart a message counts as empty from the moment the server started: nothing is removed at once.
  Ten minutes from the start, from the last seat to leave, or from when the message was posted, whichever is latest.

## The game outlives its page

Added 2026-12-19.
The owner: "no way to really see chat without quitting game, cant really minimize the game you are playing, you have to leave to return to chat".

- One game runs at a time. A provider holds which one and whether it is full size or small, and `GameWindowLayer`, mounted in `appChromeBuilder` above the router, draws it.
- The layer keeps one mounted page whose element never moves in the tree. Only its rectangle changes between full size, the small window and the slim bar, because an iframe put back into the DOM loads again and the match is lost.
- `/play/:channelId/:moduleId` is the full-size state: entering it starts that game, or brings the running one back. Starting a different game while one runs asks "Leave <game>?" first.
- "Back to chat" makes the game small and returns to where the player came from. "Leave game" closes it, and so does the page's own leave button.
- The small window has a title bar with the game's name, "Make it big" and "Leave game". It drags by the bar, resizes from every side and corner, stays inside the app window, keeps its place for the session, and rests bottom right above whatever stands at the bottom: the composer, the call strip, the recording strip and the call dock. Each of those marks itself as a `BottomSurface`, and the layer reads one measure from them instead of adding up their numbers. A toast in the same corner rises over the window.
- Below `kCompactWidth` no window fits. A slim bar says "<game> is running", returns to it on a tap and has a leave button; the page stays mounted and hidden.
- The layer sits above the navigator, so a sheet or dialog on the root navigator would be under it. While any overlay is up the layer draws nothing and the page is covered: the native view is hidden, and the frame turns `visibility: hidden` without leaving the DOM. A menu that is not a route steps the page aside the same way through `CoversPage`.
- Leaving the page any way at all (the header, the system Back button, a link, a notification) keeps the game as a small window only if the page is showing it. A page that never started, a full room or a hand-off to the system browser, ends with the route. The chat and the channel list leave room for the slim bar, and the open phone drawers hide the game, as a sheet does.
- A small window is on screen, so the page is not told it is hidden. Hiding the slim bar or covering the page sets the frame to `display: none` or `visibility: hidden`, which stops it drawing while its `document.hidden` stays false, so a hosting page would freeze the match for everyone. The web frame therefore posts `{"type":"slimm:visible","visible":false}` to the page when it hides it and `{"type":"slimm:visible","visible":true}` when it shows it again, on every change and once after a load that happened while hidden. A native view needs nothing: hiding the real web view makes it report `document.hidden` itself (not yet checked on a real Linux or Windows desktop).
- A small game never takes the keyboard from a text field: it is given focus only when it is full size, and "Make it big" gives it then. On Linux and Windows a press outside the small view calls `release`, which hands the keyboard back to Flutter.
- Switching account or server, signing out, a server whose key changed, losing the channel, or the module going away closes the game. A sheet already open under the page, or a gate (client too old, key changed, picture in picture), is counted: only overlays above the page hide a full game, and every gate hides a small one. Calls, notifications and sending messages are not touched.

## What it never does

- The page gets no session token, no cookie, no user id, no message and no file.
- The server runs nothing a page sends, and stores only what it saved or put in its store, without looking inside.
- The relay is not an authority: a modified page can cheat among the people playing. That is accepted for games among friends and said in the module guide.
