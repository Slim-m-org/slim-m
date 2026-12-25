<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0075 - livekit_client 2.13.1, with the flutter_webrtc fork left where it is

Status: accepted
Date: 2026-10-18

## Why

`livekit_client` 2.13.0 makes a server-requested session migration (`Leave{action: RESUME}`) resume the session instead of escalating to a full reconnect, so remote participants stop being dropped and re-added.
2.13.0 and 2.13.1 also stop losing reconnect requests: one that arrives while an attempt runs is kept, a reason that needs a full reconnect survives a later request, a resume whose signal socket drops again is retried, and a failed publisher negotiation goes to the reconnect path instead of escaping as an unhandled error.
Every one of those makes a blip less likely to end in `RoomDisconnectedEvent`, which is the only thing our own rejoin reacts to.

## What changed in our use

| Version | Change | Effect here |
| --- | --- | --- |
| 2.11 | Default degradation preference follows the track source | None: `video_publish_options.dart` sets both explicitly. |
| 2.11 | New `DisconnectReason` members, unknown ones fall back to `unknown` | `mapDisconnectReason` names them now (below). |
| 2.11 | `Room.connect` honours its `roomOptions` argument | None: we pass options to the `Room` constructor. |
| 2.12 | Flutter 3.38 / Dart 3.10 floor | None: the workspace is Dart 3.13. |
| 2.12 | Mic permission and audio session failures throw `TrackCreateException` / `AudioSessionException`, not `AudioProcessingException` | None: `mic_failure.dart` classifies on the platform error, and no code catches the old type. |
| 2.13.0 | libwebrtc m150, `enableWARP` and `zeroPlayoutDelay` on `initialize` | Off by default, and we do not set them. |
| 2.13.1 | Camera start bitrate hint capped at 1 Mbps on fast setups, ramping to 300 kbps on slow ones; screen share uncapped | Camera ramps up from a lower start; screen share is unchanged. |

`broadcast_manager.dart` and `track_settings.dart`, the two SDK internals we import, are byte-identical between 2.10.0 and 2.13.1.

## Disconnect reasons

`mapDisconnectReason` now maps `roomClosed` to `removed`, and `signalClose`, `connectionTimeout`, `mediaFailure` and `migration` to `connectionLost`.
Before, a server that sent any of these ended the call as `unknown`, which is not retried; `connectionLost` is, so the automatic rejoin applies.

## Reconnects are not handled twice

Our rejoin (`VoiceControllerRejoinMixin`) runs only after `RoomDisconnectedEvent`, that is after livekit has given up.
livekit's resume and full reconnect run unchanged: outside the cases under "Where the engine steps in", no code of ours repairs, retries or restarts anything while the SDK is at it, and none should.
A second layer reacting to the same blip is what the resume fix removes the need for.

Display-only observers are allowed (amended for v121, where the audit found a reconnect invisible for up to about 44 s).
The session listens to `RoomReconnecting`, `RoomResuming`, `RoomAttemptReconnect` and `RoomReconnected` (there is no `RoomRestarted` class in 2.13.1) and to nothing that acts on them.
What they may do is limited to:

- set a reconnecting flag next to `VoiceSessionState`, never a new state, because many gates key on `state == connected`;
- show that flag in the call stage's banner slot after a 2 s debounce;
- hold the roster emit during a full restart and rebuild it from the live room afterwards, because a full restart empties the SDK's remote list (narrowed below);
- pause the stall watchdog's recovery and the audio sampling, and clear the ping readout;
- log each transition and count blips into the call summary.

The roster hold is narrower than the flag (amended 2026-11-15, after two e2e failures on main traced to it).
Only `RoomReconnecting` starts it: livekit announces every reconnect, a resume included, with `RoomAttemptReconnect` first, so treating a lone attempt as a restart froze the roster through every resume, for as long as the SDK kept retrying.
It ends when the SDK lists everyone the roster shows again, without waiting for `RoomReconnected`: `Room` republishes the local tracks before it emits that event, and a publish that times out there throws out of the handler, so the event never comes.
With nobody else shown there is nothing to tell by, and the hold lasts until the event or the 60 s quiet release, as before.

## Where the engine steps in

Amended 2026-11-15, after dropping a client's signal socket around a microphone publish in the e2e harness left three wrecks the SDK never repaired.
`CallEngine`, the `Engine` subclass every call room is built on, now acts in exactly these cases, and each ends in the SDK's own machinery:

- A publish whose answer never comes takes its sender off the publisher and negotiates again.
  livekit adds the sender while it waits for the server's `TrackPublishedResponse`, so when only that answer is lost the server has a live track and the client has no publication to mute.
  On desktop the stopped audio track keeps sending, because `trackDispose` does not disable it.
- A resume that starts with a publisher offer still unanswered throws with `fullReconnectOnNext` set, so the next attempt is a full restart.
  The SDK re-applies the old answer to the new offer, which fails on the m-line order every time, and it retried that ten times over about 50 s.
- An offer still unanswered 5 s after a resume completed, over a live signal socket, asks for a full restart the way a failed negotiation does.
  An offer sent in the gap between the socket closing and the resume starting is dropped, and a publisher with no remote description waits for its answer for the rest of the call: nothing published afterwards reaches the server.
- An offer livekit still holds back although the answer it waits for has been applied is sent (added 2026-12-25).
  2.13.1 reads the signaling state and then awaits the remote description before it notes that another offer is due; an answer applied in between has already looked for that note, so the offer is never sent.
  Every join meets this window, because the first offer carries only data channels and the microphone is published while its answer is on the way: the call then looked connected with the microphone on, and nobody heard it.
  `OwedOfferWatch` acts on those two signalling facts only, never on whether anything is audible.
  livekit_client 2.14.0 fixes the order itself, so the watch goes when we move there.
- A closed engine never reports a full reconnect in progress (amended 2026-11-19).
  `Room` drops an engine disconnect while a full reconnect runs, but a server leave can close the engine during one: a resume that timed out while the SFU was stalled still connects once the SFU is back, and the `DUPLICATE_IDENTITY` leave the restart's own join earns it arrives on that stale socket.
  The engine then closed, skipped every later attempt, and the room never emitted `RoomDisconnectedEvent`, so the call stayed on screen with no connection behind it until the person left and rejoined.
  Now the room hears the disconnect, and our rejoin takes the call back as it does for any drop blamed on another device.

The session adds one repair of its own: a microphone the person wants on that has no publication, with no publish or recovery running, is published again.
A full restart clears the publications before it republishes them, and a republish that fails there leaves none and emits nothing.
While a full restart is under way the session first gives livekit 10 s to republish the microphone itself; if both publish, `LiveKitMicPort` removes whichever lands second.
Camera and screen tracks get no republish of ours: one the failed republish left capturing with no publication is stopped once the restart is over, and at a leave, so the camera light matches what the call shows (`video_orphans.dart`, amended 2026-11-18).

`serverShutdown` and `stateMismatch` now map to `connectionLost` like the other drops, so the automatic rejoin covers them.
`mapDisconnectReason` has a test row for every `DisconnectReason` value, so a value an upgrade adds is decided there.

## The fork stays

`livekit_client` 2.13.1 declares `flutter_webrtc: 1.6.2+hotfix.4`; our fork is 1.6.0 plus our commits.
A `dependency_overrides` entry ignores that constraint, and nothing in 2.13.1's Dart reaches an API the fork lacks: it analyzes, and the two options it adds are sent only when set.
Moving the fork to 1.6.2 would also take libwebrtc m150 into our native noise-gate and device-index patches on all desktop targets, which is a separate, larger change than this one.
What the older fork misses, to weigh in a later rebase: the iOS and macOS crash when a video renderer is disposed with frames still arriving (hotfix.4), closing data channels before a peer connection is disposed, and the screen-capture cursor switch.

## Alternatives

Staying on 2.10.0 keeps the forced full reconnect on migration and the dropped reconnect requests.
Rebasing the fork now buys the iOS renderer crash fix but puts every desktop voice path on a new libwebrtc in the same release as the SDK jump, so a regression could not be placed.

## Also dropped

The `device_info_plus` override in `client/pubspec.yaml` is removed: `livekit_client` 2.11 allows 13.x and `slimm_platform` already asks for `^13.2.0`.
