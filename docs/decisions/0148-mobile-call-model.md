# 0148 - Only a ringing DM call is a phone call; a voice channel is plain app audio

Status: accepted, 2026-12-02 (owner). Built 2026-12-07 on Android and in Dart; the iOS half is written and unit tested but not yet run on a device.
Amends [0057](0057-ios-background-modes.md): `audio`, `remote-notification` and `voip` stay declared, but only a DM call is reported to CallKit.

## The problem

A member said mobile calls are "treated like actual calls instead of just like an app audio call".
Every join was reported to CallKit on iOS, voice channels included, because `VoiceCallReporter.swift` ignored the `direct` flag Dart already sent.
That gave a space voice channel the green pill, the lock-screen call screen and a CallKit-owned audio session.
LiveKit's defaults then stopped other apps' audio instead of ducking it (iOS `playAndRecord` with no `duckOthers`, Android focus `gain`).
The research is `docs/research/mobile-calls-plan-2026-12-02.md`.

## Decision

Discord's in-between model.

- Phone-call treatment (CallKit on iOS, a self-managed Telecom call on Android) is for a DM call only.
  The rule is one function, `isSystemCall(direct:)` in `platform/lib/src/call_presentation.dart`, and `direct` stays the single switch.
  `scripts/lib/test_call_system_parity.py` reads the Dart, Swift and Kotlin sources and fails if the three stop agreeing.
- A voice channel is plain app audio.
  The `audio` background mode keeps it alive on iOS, and the existing `microphone` foreground service does on Android.
  No CallKit request, no `CallAudioHandOff`, no Telecom call.
- A DM call stays a system call for its whole life, answered or not.
  Ringing a killed iPhone needs PushKit and CallKit, and CarPlay and AirPods controls come with it.
- A voice channel lets other audio keep playing, behind a setting on by default: "Keep other audio playing" in Voice and screen share, phones only.
  iOS asks for `duckOthers` and keeps the voice-chat mode, so the system echo cancellation stays.
  Android asks for `gainTransientMayDuck` and keeps the communication mode.
  With the setting off, or in a DM call, LiveKit's own session applies as before.
- A voice channel gets media-style controls in place of the call screen.
  Android: the foreground notification is a call-style card with a running clock and Mute, Speaker and Hang up, public on the lock screen.
  iOS: a now-playing card with the channel name and clock, where pause mutes and play unmutes.
- When a real phone call or an alarm ends and returns the audio session, a voice channel brings its audio back itself, since CallKit no longer does.

## What was audited, not changed

Android Telecom: `ActiveCall.reportsToTelecom(direct)` was already `direct == true`, and `CallLifecycleBridge` only starts `ActiveCall` behind it, so a channel never reaches `SlimmOngoingConnection`.
The foreground service type stays `microphone`, narrowed at runtime to the permissions held, which Android 14 and Play policy accept for a call the user started and sees.
Hold music and sound clips read `category == .playAndRecord`; a channel session is still `playAndRecord` in both the default and the shared options, so they keep working without CallKit, which a device still has to confirm.

## What is not built

- The lock screen shows the channel name on Android because the card is public.
  If the name should not show while the phone is locked, switch the notification to private with a public version that omits it.

## Added later

- **iOS Live Activity for a voice channel.** The `CallActivity` widget extension shows the channel, a running clock (a timer-style `Text`, so it ticks without updates), and Mute and Hang up buttons (App Intents, iOS 17).
  It follows the presentation Dart already sends the lock-screen card: starts when the call connects, updates on a mute change, ends with the call.
  Button presses return through the same `callControl` channel as the lock-screen card.
  It needs the `top.npcserver.slimm.CallActivity` App ID, the `slim-m Call Activity App Store` profile and the `IOS_ACTIVITY_PROVISIONING_PROFILE` secret; until the secret exists the iOS release jobs skip.
- **The caller's name on the iOS DM ring.** No cleartext field and no new payload: the ring envelope already carries `caller_name`, sealed per device and only for a device that asked for content.
  `VoipCallHandler` opens that seal with the push key the app already shares through the keychain group, then reports CallKit; any failure reports "Incoming call" exactly as before.

## Verified, and what still needs hardware

Run on the Android emulator against a local server and LiveKit: the notification card, its Mute, Speaker and Hang up buttons, the audio focus request, and its release on leave.
Unit tested only: every Dart decision, the iOS `callStarted` branching and the now-playing mapping (XCTest, run in CI), and the source parity gate.
Needs an iPhone: the Live Activity (start, mute, hang up, end, a killed app, activities turned off), the caller's name on a ring from a killed app and on a locked phone, no green pill or call screen for a channel, ten minutes locked in a channel, music ducking and resuming, echo on the loudspeaker with ducking, a cellular call interrupting and the call recovering, the now-playing card, AirPods, and a DM call from a killed app.
The Android and iOS checklists are in `docs/OPEN-QUESTIONS.md`.
