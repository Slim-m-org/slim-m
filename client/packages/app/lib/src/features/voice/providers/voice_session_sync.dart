// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the session's state stream drives the call state: the lifecycle report, the heartbeat, the clock and a drop's rejoin.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import 'call_foreground_keeper.dart';
import 'call_recap.dart';
import 'voice_auto_rejoin.dart';
import 'voice_call_clock.dart';
import 'voice_call_heartbeat.dart';
import 'voice_call_lifecycle_report.dart';
import 'voice_video_blocking.dart';
import 'voice_input_settings.dart';
import 'voice_rejoin.dart';
import 'voice_screen_share.dart';
import 'voice_share_resume.dart';
import 'voice_state.dart';
import 'voice_state_access.dart';

/// How long a plain removal waits for the server's word that it was a move.
@visibleForTesting
var voiceRemovalGrace = const Duration(milliseconds: 1500);

class VoiceSessionSync {
  VoiceSessionSync({
    required this.session,
    required this.access,
    required this.callLifecycle,
    required this.isDirectCall,
    required this.foreground,
    required this.heartbeat,
    required this.autoRejoin,
    required this.callClock,
    required this.rejoin,
    required this.shareResume,
    required this.input,
    required this.blocking,
    required this.share,
    required this.activity,
    required this.republishDeafened,
    required this.reportOpenMicrophone,
    required this.repeatQuiet,
    required this.log,
  }) {
    rejoin.onHeldElsewhere = () => heartbeat.stop(disown: true);
  }

  final VoiceSession session;
  final VoiceStateAccess access;
  final CallLifecycleChannel callLifecycle;

  /// Whether the call on this channel is a DM call, the only kind the system call list hears about on Android.
  final bool Function(String channelId) isDirectCall;
  final CallForegroundKeeper foreground;
  final VoiceCallHeartbeat heartbeat;
  final VoiceAutoRejoin autoRejoin;
  final VoiceCallClock callClock;
  final VoiceRejoin rejoin;
  final VoiceShareResume shareResume;
  final VoiceInputSettings input;
  final VoiceVideoBlocking blocking;
  final VoiceScreenShare share;
  final CallActivityTracker activity;

  /// Tells a call this client just connected or reconnected to that it is still deafened.
  final void Function() republishDeafened;

  /// Tells people outside the call that this client's microphone is open.
  final void Function() reportOpenMicrophone;

  /// Repeats the quiet speaking report for a call.
  final void Function(String channelId) repeatQuiet;
  final void Function(String message, {Object? detail}) log;

  VoiceState get _current => access.state;

  bool _microphoneUnreported = false;

  /// Runs after each beat the server recorded; the server only passes a microphone report on for a call it has a beat of.
  /// The roster that outsiders read on this join came before the microphone's first packet, so it says "microphone off".
  void onBeat(String channelId) {
    repeatQuiet(channelId);
    if (!_microphoneUnreported) return;
    _microphoneUnreported = false;
    _reportIfOpen();
  }

  void _reportIfOpen() {
    if (_current.microphoneEnabled && !input.pushToTalkEnabled) {
      reportOpenMicrophone();
    }
  }

  /// Applies the session's roster to the call state.
  void onParticipants(List<VoiceParticipant> participants) {
    activity.observe(participants);
    unawaited(callClock.adoptServerStart(access));
    // Trust the session's view of the local participant over the local toggle: the SFU is what actually decides whether a track is live.
    final sharing = participants.any((x) => x.isLocal && x.isScreenSharing);
    final camera = participants.any((x) => x.isLocal && x.isCameraOn);
    if (sharing) share.cancelBroadcastDeadline();
    foreground.media(camera: camera, sharing: sharing);
    access.state = _current.copyWith(
      participants: participants,
      screenSharing: sharing,
      shareAudio: sharing ? share.shareAudioNow() : ShareAudio.none,
      cameraEnabled: camera,
      awaitingBroadcast: sharing ? false : _current.awaitingBroadcast,
    );
  }

  Timer? _removalHold;
  bool _removalGraceSpent = false;

  /// Drops a held removal because the server moved the call, so the move is a switch and no failure.
  void cancelHeldRemoval() {
    _removalHold?.cancel();
    _removalHold = null;
  }

  /// Applies one session state change to the call state, starting or stopping what depends on a live call.
  void onSessionState(VoiceSessionState s) {
    if (s != VoiceSessionState.failed) cancelHeldRemoval();
    final dropped = _classifiedDisconnect();
    if (s == VoiceSessionState.failed &&
        dropped == VoiceDisconnect.removed &&
        !_removalGraceSpent) {
      _holdRemoval();
      return;
    }
    final channelId = _current.channelId;
    reportCallLifecycle(
      callLifecycle,
      s,
      channelId: channelId,
      microphoneEnabled: _current.microphoneEnabled,
      direct: channelId != null && isDirectCall(channelId),
    );
    if (s == VoiceSessionState.failed && dropped != null) {
      heartbeat.stop();
      input.stopWatchingSpaceNoiseSuppression();
      log('The call ended: ${dropped.name}', detail: dropped.message);
      shareResume.noteDrop(
        wasSharing:
            session.droppedWhileSharing && VoiceRejoin.rejoinableDrop(dropped),
      );
      rejoin.endCallForDrop(dropped);
      // After the rejoin is queued, so the service is never stopped and started again around it.
      foreground.sessionState(s);
      return;
    }
    foreground.sessionState(s);
    _syncHeartbeat(s);
    // A refused join's failure stays on screen when the session goes idle under it.
    if (s == VoiceSessionState.idle && _showsRefusal) return;
    // The clock starts at the connected transition only; see VoiceCallClock.
    access.state = switch (s) {
      VoiceSessionState.connected when _current.connectedAt == null =>
        _current.copyWith(
          state: s,
          connectedAt: callClock.beginHere(),
          joinedAt: clock.now(),
        ),
      VoiceSessionState.idle || VoiceSessionState.failed => _current.copyWith(
        state: s,
        clearConnectedAt: true,
      ),
      _ => _current.copyWith(state: s),
    };
    // The session forgot the list for the new room; connecting too, or a hidden stream is heard until the join ends.
    if (s == VoiceSessionState.connecting) blocking.pushBlocked();
    if (s == VoiceSessionState.connected) {
      blocking.pushBlocked();
      // The attribute lived on the participant the last connection had.
      if (_current.deafened) republishDeafened();
      unawaited(callClock.adoptServerStart(access));
      unawaited(shareResume.onConnected());
    }
  }

  /// The SFU's removal lands before the server's move frame, so a removal alone waits for that frame.
  void _holdRemoval() {
    cancelHeldRemoval();
    _removalHold = Timer(voiceRemovalGrace, () {
      _removalHold = null;
      _removalGraceSpent = true;
      try {
        onSessionState(VoiceSessionState.failed);
      } finally {
        _removalGraceSpent = false;
      }
    });
  }

  bool get _showsRefusal =>
      _current.state == VoiceSessionState.failed &&
      _current.error != null &&
      !_current.joining;

  /// livekit rebuilt the connection, which rejoined this client as a participant with no deafened mark and a microphone still to come.
  void onTransportRestarted() {
    if (_current.deafened) republishDeafened();
    _reportIfOpen();
  }

  /// A drop the SFU decided on: the reason, or the server's own word that the call moved, is the only thing that can tell
  /// "you joined elsewhere" from "your network went". A `removed` that
  /// arrives while this client's own heartbeat has been failing is far
  /// more likely the server's stale-heartbeat sweep than a moderator.
  VoiceDisconnect? _classifiedDisconnect() {
    final raw = session.lastDisconnect;
    if (raw != null && rejoin.movedAway(_current.channelId)) {
      return VoiceDisconnect.movedToOtherDevice;
    }
    if (raw == VoiceDisconnect.removed && rejoin.timedOut) {
      return VoiceDisconnect.timedOut;
    }
    final lagging = raw == VoiceDisconnect.removed && heartbeat.isLagging;
    return lagging ? VoiceDisconnect.heartbeatLagEviction : raw;
  }

  void _syncHeartbeat(VoiceSessionState s) {
    switch (s) {
      case VoiceSessionState.connected:
        _microphoneUnreported = true;
        // Not gated on lifecycle: only termination may let this lapse.
        heartbeat.start(_current.channelId);
        input.watchSpaceNoiseSuppression();
        autoRejoin.connected();
        rejoin.connected();
        if (_current.rejoining) {
          access.state = _current.copyWith(rejoining: false);
        }
      case VoiceSessionState.idle:
      case VoiceSessionState.failed:
        heartbeat.stop();
        input.stopWatchingSpaceNoiseSuppression();
      default:
        break;
    }
  }
}
