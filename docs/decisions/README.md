<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Decision records

One record per decision, numbered in the order they were written.
The status column is the start of each record's own `Status:` line; the record has the full text, including what is and is not built.
This index is written by hand from the records, so add a row when you add a record, using the next free number.

`scripts/lib/test_decision_index.py` fails on a record with no row, a number used twice, a row that links a missing file or the wrong number, and a first heading that does not start with the record's own number as `# NNNN - `.
Take the next free number from `origin/main` at the moment you open the PR, since two branches can claim the same one.

| Record | Title | Status |
| --- | --- | --- |
| [0001](0001-owner-decisions.md) | Owner decisions on the ten open planning questions | accepted |
| [0002](0002-architecture-followups.md) | Architecture follow-up decisions | accepted |
| [0003](0003-library-decisions.md) | Library and tooling decisions from the validation pass | accepted (technical) |
| [0004](0004-visual-identity-review.md) | Visual identity review | accepted |
| [0005](0005-threads.md) | Threads | built |
| [0006](0006-channel-categories.md) | Channel categories are containers, not the channel's type | accepted |
| [0007](0007-extensions-and-untrusted-execution.md) | Extensions, and why untrusted execution can only ever live behind one | superseded by 0021 |
| [0008](0008-space-analytics.md) | Space usage analytics | built |
| [0009](0009-reactions-pins-polls-reconciliation.md) | The reconciliation debt reactions, pins and polls do not have, and would not need if they ever gained one | designed, not built |
| [0010](0010-canvas-media-tiles.md) | Canvas media tiles: camera and screen share as movable AR objects | accepted |
| [0011](0011-per-channel-permissions.md) | Per-channel permissions | built, 2026-08-09 |
| [0012](0012-desktop-window-shell.md) | Desktop window shell | built |
| [0013](0013-settings-container-system.md) | One container system for settings and administration | accepted |
| [0014](0014-canvas-video-subscription-culling.md) | Viewport-driven video subscription culling on the canvas | accepted, implemented |
| [0015](0015-moderation-audit-trail.md) | Moderation keeps its history in a log, not in the tables that hold current state | accepted, implemented |
| [0016](0016-message-deletion-has-no-hierarchy.md) | Message deletion has no hierarchy, and no appeal path exists in the product | accepted, implemented |
| [0017](0017-unified-canvas-items-and-context-menu.md) | One canvas item, one right-click menu | accepted; not yet built |
| [0018](0018-confirmation-toasts-and-why-errors-never-are.md) | Confirmation toasts, and why errors never are | accepted, implemented |
| [0019](0019-link-unfurling-and-ssrf-defense.md) | Link unfurling, and the SSRF defense it demands | accepted |
| [0020](0020-desktop-update-notifier.md) | The desktop update notifier is install-format aware | accepted |
| [0021](0021-modules-and-the-dock.md) | Modules and the Dock | accepted (implementation phased) |
| [0022](0022-module-extensibility-and-evolution.md) | Module extensibility and evolution | accepted |
| [0023](0023-mediated-host-capabilities.md) | Mediated host capabilities | accepted |
| [0024](0024-silent-sign-outs.md) | Silent sign-outs are diagnosed before they are fixed | accepted (diagnosis); remedy deferred |
| [0025](0025-update-strategy.md) | How every surface of slim-m gets its updates | accepted |
| [0026](0026-polyglot-code-runner.md) | One runner service for the common languages, modules for the odd ones | accepted |
| [0027](0027-module-scene-sound.md) | Module scene sound | accepted |
| [0028](0028-bot-accounts.md) | Bot accounts | accepted, implemented |
| [0029](0029-drafts-are-persisted.md) | Drafts are persisted, and are the one local-only table | accepted |
| [0030](0030-incoming-webhooks.md) | Incoming webhooks, and the authorship model they force | accepted |
| [0031](0031-bot-command-registration.md) | Bot command registration | accepted |
| [0032](0032-voice-participant-webhooks.md) | Voice participant events come from LiveKit webhooks, not client self-report | accepted |
| [0033](0033-notification-schedule.md) | The notification schedule: per-weekday hours, timezone-correct, with an off-hours policy | accepted |
| [0034](0034-read-state-across-devices.md) | Read state across devices: the marker is per account, and push consults it | accepted |
| [0035](0035-module-or-bot.md) | When something is a module and when it is a bot (amended 2026-10-18: modules can fetch and run on a timer) | accepted |
| [0036](0036-security-check-first-join-only.md) | The security check shows on first join only | accepted |
| [0037](0037-ephemeral-bot-messages.md) | Ephemeral bot messages | accepted, implemented |
| [0038](0038-module-caller-id.md) | A module is told an opaque caller id and nothing else | accepted |
| [0039](0039-bot-message-buttons.md) | Buttons on bot messages, and private answers to a press | accepted, implemented |
| [0040](0040-call-mini-player-and-pop-out.md) | Mini-player, desktop pop-out and phone picture-in-picture | accepted |
| [0041](0041-per-user-installs-and-signed-self-update.md) | Per-user installs and signed self-update | accepted |
| [0042](0042-encrypt-local-database.md) | Encrypt the local device database | accepted |
| [0043](0043-module-scene-timeline.md) | A scene declares its motion; the client plays it | accepted |
| [0044](0044-rich-presence.md) | Rich presence: what someone is listening to or playing | accepted |
| [0045](0045-bot-contributed-ui.md) | Menu entries and call controls a bot contributes | accepted, implemented |
| [0046](0046-more-than-one-module-source.md) | More than one module source | accepted |
| [0047](0047-call-dock.md) | The call dock | accepted; partly built |
| [0048](0048-totp-two-factor.md) | TOTP two-factor authentication | accepted |
| [0049](0049-per-channel-notification-behaviour.md) | a per-channel notification override decides the badge too | accepted |
| [0050](0050-watch-party-sync-authority-and-direct-play.md) | The watch party keeps its shared track and gains per-viewer direct play | accepted; stage 1 built |
| [0051](0051-who-reacted.md) | Who left a reaction is readable on request, never on the wire | accepted |
| [0052](0052-version-reports-claimed.md) | /version says whether the deployment is claimed | accepted |
| [0053](0053-custom-emoji-names-search-and-typed-shortcodes.md) | Custom emoji names, search, and what a typed shortcode does | accepted |
| [0054](0054-push-preview-default-on.md) | Push previews are an account choice, on by default | accepted |
| [0055](0055-member-nicknames.md) | An administrator can give a member or bot a space-local name | accepted |
| [0056](0056-activity-art-source-and-spotify-link-feedback.md) | Activity carries a source label and Spotify cover art, and Spotify linking reports what happened | accepted |
| [0057](0057-ios-background-modes.md) | iOS declares audio and voip, and constructs the PushKit registrar | accepted |
| [0058](0058-phone-landscape-for-full-screen-call-video.md) | A phone may rotate only while a call's video is full screen | accepted |
| [0059](0059-request-panics-answer-500.md) | A panic in a request handler answers 500; any other panic still ends the process | accepted |
| [0060](0060-bigger-avatars.md) | Avatars one step bigger in messages, members and DMs | accepted |
| [0061](0061-space-settings-room.md) | Space settings gets a bigger panel and a wider cap for list panes | accepted |
| [0062](0062-display-density.md) | Message density, group spacing and interface scale in Appearance | accepted |
| [0063](0063-confirmation-levels.md) | How strongly each permanent or security action is confirmed | accepted |
| [0064](0064-category-permissions.md) | Category permissions, by syncing channels to their category | accepted |
| [0065](0065-temporary-voice-rooms.md) | Temporary voice rooms, as a voice channel setting | accepted |
| [0066](0066-voice-call-history.md) | A voice channel's call history | accepted |
| [0067](0067-module-install-consent.md) | Module install consent | accepted |
| [0068](0068-multiple-servers-in-one-app.md) | One app, several servers, switched from the top left | accepted |
| [0069](0069-bot-prefix-assignment.md) | The server assigns each bot a prefix and refuses a command clash | accepted |
| [0070](0070-space-scoped-settings.md) | Settings that follow the Space | accepted |
| [0071](0071-move-members.md) | Moving members between voice channels | accepted |
| [0072](0072-editable-canvas-notes.md) | Canvas notes can be edited in place | accepted |
| [0073](0073-shared-canvas-board.md) | The canvas is one shared board | accepted |
| [0074](0074-profile-banner-image.md) | Profile banner image | accepted |
| [0075](0075-livekit-client-2-13.md) | livekit_client 2.13.1, with the flutter_webrtc fork left where it is | accepted |
| [0076](0076-remappable-call-shortcuts.md) | Mute, deafen and push-to-talk can be remapped | accepted |
| [0077](0077-hang-up-summary.md) | A summary and Rejoin after hanging up a voice channel | accepted |
| [0078](0078-flutter-webrtc-fork-on-1-6-2.md) | The flutter_webrtc fork moves onto upstream 1.6.2+hotfix.4 | accepted |
| [0079](0079-message-toolbar-in-the-overlay.md) | The message hover toolbar lives in the overlay | accepted |
| [0080](0080-board-containment.md) | Nothing leaves the board | accepted |
| [0081](0081-canvas-tile-fullscreen-keeps-the-canvas.md) | Full screen on a canvas tile keeps the canvas | accepted |
| [0082](0082-personal-canvas-view.md) | A personal view beside the shared board | accepted |
| [0083](0083-bot-token-reissue-select-menus-and-forms.md) | Bot token re-issue, select menus and forms | accepted |
| [0084](0084-data-exports.md) | A member exports their own data, an administrator exports the space, as one tar archive | accepted |
| [0085](0085-canvas-clear-purge-and-paging.md) | A clear spares locked objects, erased canvas content is purged, and a big board pages in | accepted |
| [0086](0086-avatar-tiles-leave-the-board.md) | Avatar tiles leave the board, the roster moves to the dock, and ink paints above tiles | accepted |
| [0087](0087-sequenced-canvas-reducer-and-paged-first-read.md) | One sequenced canvas reducer, and a paged first read | accepted |
| [0088](0088-catppuccin-mocha-theme.md) | Catppuccin Mocha is the fourth app theme | accepted |
| [0089](0089-soft-dark-and-forest-themes.md) | Soft dark and Forest are the fifth and sixth app themes | accepted |
| [0090](0090-modules-as-the-extension-surface.md) | Modules become the extension surface: events, interceptors, data, settings and UI slots, with connectors for the rest | accepted |
| [0091](0091-module-platform-phase-1-contracts.md) | Module platform, phase 1 contracts | accepted |
| [0092](0092-server-hardening-review-answers.md) | Server hardening review answers: own factor for TOTP policy, the role ladder and the Space owner (2026-11-16), the rest accepted | accepted |
| [0093](0093-attachment-text-extraction.md) | Search matches text inside text, code and PDF attachments, extracted in the background and bounded | accepted |
| [0094](0094-canvas-mouse-controls-and-zoom-bounds.md) | Canvas mouse controls: right-hold tool wheel, board-cover zoom floor, screen-feel pen size | accepted |
| [0095](0095-group-dms.md) | Group DMs: 3 to 8 participants, a roster table beside the pair table, blocks gate adds, a call rings everyone | accepted |
| [0096](0096-screen-overlay.md) | Viewers draw on a shared screen, shown by a click-through overlay on the sharer's real screen | accepted |
| [0097](0097-one-people-panel-for-follow-and-call.md) | One people panel for the call, following and summoning | accepted |
| [0099](0099-private-scenes.md) | A scene can be private to the person who pressed, which needs add-on API 2 | accepted |
| [0100](0100-module-safety-contracts.md) | Module safety: API ranges, member data purge, host-bound secrets, interceptors and the deny-only permission hook | accepted |
| [0101](0101-halloween-theme-and-backdrops.md) | Halloween is the seventh palette, and a theme can carry a procedural backdrop | accepted |
| [0102](0102-call-quality-batch-v121.md) | Call quality batch for v121: Strong stays opt-in, Data saver shares use the small layer, reconnect is display only, LiveKit 1.13.11 after staging | accepted |
| [0103](0103-level-after-suppression.md) | Strong levels the microphone after suppression: libwebrtc's auto gain goes off and the chain's leveler takes over | accepted |
| [0104](0104-personal-background-picture.md) | A personal background picture, with panes half translucent over it and a measured contrast floor | accepted |
| [0105](0105-module-call-audio.md) | Modules hear a call as text, from a listener the operator runs, only while everyone in it agrees | accepted (phase 1 built) |
| [0108](0108-admin-alerts-and-verified-backups.md) | Verified nightly backups with a status Storage shows, and operator alerts to MANAGE_SERVER holders with dedupe, a 6 hour rate limit and a mute | accepted |
| [0106](0106-space-theme-store.md) | A Space theme store: full themes (colours, backdrop effect, picture) exported to a file, published by members, defaulted by admins | accepted |
| [0107](0107-voice-activity-notices.md) | Opt-in notices when a call starts, grows or goes live: per channel, limited to one per ten minutes, pushed and shown in app | accepted |
| [0109](0109-more-module-events.md) | Modules hear message edits, voice joins and leaves, screen shares, role changes and poll votes, and who reacted | accepted |
| [0110](0110-favorites.md) | Favorites: GIFs and message media, kept as references | accepted |
| [0111](0111-personal-space-is-called-notes.md) | A personal space is called Notes, not You | accepted |
| [0112](0112-identity-five-words.md) | Pin silently, warn on change, spell the key as five words | accepted |
| [0113](0113-call-transcripts.md) | Call transcripts are part of the call, kept by the server, searchable, with a Space mode and retention | accepted |
| [0114](0114-call-stage-fit.md) | The call stage fits shares, cameras and people into the box: pinned, bento and justified rows, cameras never hidden at the end | accepted |
| [0115](0115-steam-game-status.md) | The game a member plays comes from their linked Steam account, not from the machine | accepted |
| [0116](0116-context-window-for-old-search-hits.md) | An old search hit opens a read-only window around it | accepted |
| [0117](0117-windows-window-share-overlay.md) | On Windows, viewers' marks on a shared window reach the sharer's screen | accepted |
| [0118](0118-soundboard.md) | A soundboard of short clips the Space owns, played locally by each listener | accepted |
| [0119](0119-voice-messages.md) | Voice messages, with optional transcripts from the speech listener the calls already use | accepted |
| [0120](0120-nested-categories.md) | Categories nest two levels deep, and a sub-category's audience can be narrower than its parent's | accepted |
| [0121](0121-stamps.md) | Stamps: emoji and pictures on a shared screen, which fade, and on the board, which stay | accepted |
| [0122](0122-theme-gallery.md) | Theme gallery: themes as live miniatures inside Settings | accepted |
| [0123](0123-spotify-link-cards.md) | Spotify links preview as the item, with a Play button that plays inline on web and opens Spotify elsewhere | accepted |
| [0124](0124-view-server-as-role.md) | View server as a role: a server-computed, read-only, audited preview of what one role sees | accepted |
| [0125](0125-private-categories.md) | A category is made private with a switch, and says who can see it | accepted |
| [0126](0126-only-the-author-edits.md) | Only a message's author can edit it; moderators delete instead | accepted |
| [0127](0127-canvas-spectators.md) | A member who cannot draw spectates the canvas | accepted |
| [0128](0128-in-app-youtube-player.md) | YouTube links play in the app, in place in the message; on desktop a playing video moves to a panel when its message leaves | accepted |
| [0129](0129-server-logging-modes.md) | One server logging component, three modes an admin switches live, and log files that survive a redeploy | accepted |
| [0130](0130-one-sign-in-form.md) | One form signs in and creates accounts, and the server says which | accepted |
| [0131](0131-module-room-state.md) | Modules keep a small shared state per call or channel: inputs run one at a time, everyone who can see the room gets each state, memory only | accepted |
| [0132](0132-dock-panels.md) | A module can keep a panel open beside the chat, from the Apps menu | accepted |
| [0133](0133-module-call-scene.md) | A module fills a scene on the call's stage: the `room/1` answer carries a `scene/1` drawn from the state, kept and sent with it | accepted |
| [0134](0134-connector-runtime-supervisor.md) | Host-run connectors go through a separate supervisor that owns the container runtime socket | accepted |
| [0135](0135-copr-follows-main.md) | The Fedora COPR channel follows main, and only main publishes | accepted |
| [0136](0136-do-not-disturb-silences-chat.md) | Do not disturb silences chat pushes, chimes and banners too, not only calls | accepted |
| [0137](0137-canvas-edges.md) | Canvas edges: connections between objects | accepted |
| [0138](0138-canvas-note-style-and-in-place-editing.md) | Canvas notes are edited in place, styled with four optional props the server merges, and rendered as Markdown | accepted |
| [0139](0139-canvas-channels.md) | Canvas channels, and the canvas as a setting on voice channels | accepted |
| [0141](0141-web-session-storage.md) | Where the web client keeps its sign-in (A) | accepted, implemented |
| [0142](0142-text-to-speech-command.md) | `/tts`: the listener speaks a line into the call with Piper as a labelled participant, and the text goes to the chat | accepted |
| [0144](0144-change-nickname.md) | `CHANGE_NICKNAME`: set your own space nickname, on for `@everyone` | accepted |
| [0145](0145-canvas-frames.md) | Canvas frames: a titled box that holds other objects, with membership stored on the member | accepted |
| [0146](0146-canvas-comments.md) | Comment threads on canvas objects | accepted |
| [0147](0147-canvas-render.md) | A server-side picture of a board: SVG drawn in Rust from the stored objects, PNG through resvg, as a layout aid for HTTP agents | accepted |
| [0148](0148-mobile-call-model.md) | Only a ringing DM call is a phone call; a voice channel is plain app audio | accepted, Android and Dart built, iOS unverified |
| [0149](0149-module-web-apps.md) | A module can ship a web app: one sandboxed page, with a realtime room, opened inside the app | accepted, being built |
| [0150](0150-canvas-opening-view-and-scale.md) | Canvas opening view: a quarter-of-the-shared-area or content frame, 100% stays the shared area, extent cues and an overview | accepted |
| [0151](0151-discord-compatible-api.md) | A Discord-compatible bot API beside the native one | accepted |
| [0152](0152-copying-a-discord-server.md) | A discord server is copied by its owner's own bot | accepted |
| [0153](0153-server-size-budget-36-mib.md) | The server binary's size budget is 36 MiB | accepted |
| [0154](0154-private-threads-by-bots.md) | Bots can start private threads | accepted |
| [0155](0155-polls-ten-answers-secret-votes.md) | Polls take two to ten answers, and votes stay secret | accepted |
| [0156](0156-switching-the-discord-api-off.md) | `SLIMM_DISCORD_API=off` closes the compatible API | accepted |
| [0157](0157-encrypt-server-database.md) | The server's database can be encrypted at rest | accepted |
| [0158](0158-copy-the-database-before-an-update.md) | The database is copied before an update changes it | accepted |
| [0159](0159-parakeet-writes-english-calls.md) | Parakeet writes down English calls, whisper everything else | accepted |
| [0160](0160-the-compatible-api-is-made-on-first-use.md) | The Discord-compatible API is made on first use | accepted |
| [0161](0161-the-first-minutes.md) | The first minutes ask for as little as they can | accepted |
| [0162](0162-only-the-server-ends-a-sign-in.md) | Only a server that says so ends a sign-in | accepted |
| [0163](0163-moving-from-slack.md) | Moving from Slack reads the export file, never the account | accepted, "No sign-in with Slack" replaced by 0164 |
| [0164](0164-linking-slack.md) | A linked Slack account proves a person and their workspace | accepted, off by default |
| [0165](0165-this-was-me.md) | A member asks for an old account and an administrator answers when they have time | accepted |
| [0166](0166-sign-in-portal.md) | One sign-in portal proves who somebody is on Discord or Slack | accepted, not running yet |
| [0167](0167-one-light-and-one-dark-theme.md) | One light and one dark theme, and a picture belongs to its theme | accepted |
| [0168](0168-a-server-gets-its-own-push-key.md) | A self-hosted server gets its own push relay key, and new ones use the official relay | accepted |
| [0169](0169-slack-names.md) | A linked Slack account shows its name and workspace | accepted |
| [0170](0170-debug-reports-for-triage.md) | Debug reports that can be replayed, and a permission to read them | accepted |
| [0171](0171-end-to-end-encrypted-calls.md) | Calls are end-to-end encrypted with keys that live as long as the call | accepted |
| [0172](0172-join-checks.md) | A new account can wait on one or several steps before it is in | accepted |
| [0173](0173-raised-hand-and-soundboard-switch.md) | Raised hands in order, a soundboard switch, and one question about what a Space is for | accepted |
| [0174](0174-your-spaces-follow-you.md) | Your Spaces follow you, kept locked in the official Space | accepted |
| [0175](0175-the-way-into-a-space.md) | The way into a Space says that each Space has its own account | accepted |
| [0176](0176-exact-role-colours.md) | A role can have any colour, and the screen keeps it readable | accepted |
| [0177](0177-one-noise-filter-at-a-time.md) | Strong and Strongest run without libwebrtc's noise suppression in front of them | accepted |
| [0180](0180-original-or-optimized-files.md) | Original or compressed files, when a server is copied and later | built, videos with an optional video transcoder; hosted Spaces have none yet |
| [0181](0181-one-short-space-settings-list.md) | One short list of Space settings, with tabs inside a page | accepted |
| [0182](0182-ready-made-bots.md) | The app writes the compose file for our own bots | accepted |
| [0183](0183-online-in-another-space.md) | A green ring for somebody online with another Space on their screen | accepted |
| [0184](0184-offline-view.md) | What is stored shows at once, offline or not | accepted |
| [0185](0185-studio-microphone.md) | Studio sends the microphone unprocessed, at 192 kbps in the music mode | accepted |
