// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The low-churn half of [VoiceState]: everything except
/// [VoiceState.participants].
///
/// `voiceControllerProvider` bundles a call's roster - which changes on
/// every join, leave, mute and speaking flicker - together with fields like
/// [VoiceFlags.cameraEnabled], [VoiceFlags.deafened] and [VoiceFlags.error]
/// that change rarely by comparison. A widget that only cares about the
/// latter used to rebuild on the former anyway, since both lived in one
/// `ref.watch(voiceControllerProvider)`.
///
/// [voiceFlagsProvider] and [voiceParticipantsProvider] are the split: each
/// forwards a `select` over the same underlying [VoiceController], so a
/// watcher of one is never notified by a change that only touches the other.
/// A helper that draws mic/camera/deafen controls should take a [VoiceFlags]
/// rather than a [VoiceState] - that way its signature makes it impossible to
/// thread the roster through by accident.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import 'call_recap.dart';
import 'voice_state.dart' show ShareAudio;
import 'mic_level_ballistics.dart';
import 'voice_controller.dart';
import 'voice_settings_controller.dart' show voiceSettingsControllerProvider;

class VoiceFlags {
  const VoiceFlags({
    this.channelId,
    this.state = VoiceSessionState.idle,
    this.joining = false,
    this.rejoining = false,
    this.reconnecting = false,
    this.microphoneEnabled = true,
    this.cameraEnabled = false,
    this.cameraPending = false,
    this.screenSharing = false,
    this.sharePause = SharePauseState.none,
    this.nothingWasShared = false,
    this.awaitingBroadcast = false,
    this.shareAudio = ShareAudio.none,
    this.canPublish = true,
    this.joinedMuted = false,
    this.deafened = false,
    this.error,
    this.retryable = true,
    this.endedElsewhere = false,
    this.connectedAt,
    this.recap,
    this.justLeftChannelId,
    this.justLeftAt,
  });

  factory VoiceFlags.from(VoiceState state) => VoiceFlags(
    channelId: state.channelId,
    state: state.state,
    joining: state.joining,
    rejoining: state.rejoining,
    reconnecting: state.reconnecting,
    microphoneEnabled: state.microphoneEnabled,
    cameraEnabled: state.cameraEnabled,
    cameraPending: state.cameraPending,
    screenSharing: state.screenSharing,
    sharePause: state.sharePause,
    nothingWasShared: state.nothingWasShared,
    awaitingBroadcast: state.awaitingBroadcast,
    shareAudio: state.shareAudio,
    canPublish: state.canPublish,
    joinedMuted: state.joinedMuted,
    deafened: state.deafened,
    error: state.error,
    retryable: state.retryable,
    endedElsewhere: state.endedElsewhere,
    connectedAt: state.connectedAt,
    recap: state.recap,
    justLeftChannelId: state.justLeftChannelId,
    justLeftAt: state.justLeftAt,
  );

  /// See [VoiceState.callLive].
  bool get callLive =>
      channelId != null && (state == VoiceSessionState.connected || rejoining);

  /// Whether the call controls belong on screen for [channel]: connected
  /// there, or inside its bounded auto-rejoin, where the call is still ours
  /// to mute or leave. One rule for the voice stage and the canvas dock, so
  /// they cannot disagree about whether a call is up.
  bool inCallStageFor(String channel) =>
      channelId == channel &&
      (state == VoiceSessionState.connected || rejoining);

  final String? channelId;
  final VoiceSessionState state;
  final bool joining;

  /// See [VoiceState.rejoining].
  final bool rejoining;

  /// See [VoiceState.reconnecting].
  final bool reconnecting;
  final bool microphoneEnabled;
  final bool cameraEnabled;

  /// See [VoiceState.cameraPending].
  final bool cameraPending;
  final bool screenSharing;

  /// See [VoiceState.sharePause].
  final SharePauseState sharePause;

  /// See [VoiceState.nothingWasShared].
  final bool nothingWasShared;

  /// A running share that has no picture for now.
  bool get showsSharePaused =>
      screenSharing && sharePause == SharePauseState.paused;

  /// A running share whose window is minimized or hidden.
  bool get showsShareWindowHidden =>
      screenSharing && sharePause == SharePauseState.windowHidden;

  /// A share the system's chooser has yet to give a source; it is not published before that.
  bool get showsNothingShared => sharePause == SharePauseState.nothingChosen;

  /// A running share whose screen has given no picture yet.
  bool get showsNoPictureYet =>
      screenSharing && sharePause == SharePauseState.noPicture;
  final bool awaitingBroadcast;
  final ShareAudio shareAudio;
  final bool canPublish;

  /// See [VoiceState.joinedMuted].
  final bool joinedMuted;
  final bool deafened;
  final String? error;
  final bool retryable;
  final bool endedElsewhere;
  final DateTime? connectedAt;
  final CallRecap? recap;
  final String? justLeftChannelId;
  final DateTime? justLeftAt;

  @override
  bool operator ==(Object other) =>
      other is VoiceFlags &&
      other.channelId == channelId &&
      other.state == state &&
      other.joining == joining &&
      other.rejoining == rejoining &&
      other.reconnecting == reconnecting &&
      other.microphoneEnabled == microphoneEnabled &&
      other.cameraEnabled == cameraEnabled &&
      other.cameraPending == cameraPending &&
      other.screenSharing == screenSharing &&
      other.sharePause == sharePause &&
      other.nothingWasShared == nothingWasShared &&
      other.awaitingBroadcast == awaitingBroadcast &&
      other.shareAudio == shareAudio &&
      other.canPublish == canPublish &&
      other.joinedMuted == joinedMuted &&
      other.deafened == deafened &&
      other.error == error &&
      other.retryable == retryable &&
      other.endedElsewhere == endedElsewhere &&
      other.connectedAt == connectedAt &&
      other.recap == recap &&
      other.justLeftChannelId == justLeftChannelId &&
      other.justLeftAt == justLeftAt;

  @override
  int get hashCode => Object.hashAll([
    channelId,
    state,
    joining,
    rejoining,
    reconnecting,
    microphoneEnabled,
    cameraEnabled,
    cameraPending,
    screenSharing,
    (sharePause, nothingWasShared),
    awaitingBroadcast,
    shareAudio,
    canPublish,
    joinedMuted,
    deafened,
    error,
    retryable,
    endedElsewhere,
    connectedAt,
    recap,
    Object.hash(justLeftChannelId, justLeftAt),
  ]);
}

/// Whether this device is in a call, or on its way into or back into one.
bool callUnderWay(VoiceFlags voice) =>
    voice.rejoining ||
    voice.state == VoiceSessionState.connected ||
    voice.state == VoiceSessionState.connecting;

/// Whether [voice] describes a live call somewhere other than [channelId]:
/// the one case an arrival still has to ask about before joining.
///
/// `voice.joining` covers the window a join has already claimed
/// [VoiceState.channelId] but has not yet moved [VoiceState.state] off
/// whatever it was before (the token round trip in
/// [VoiceController.join] carries no state transition of its own) - without
/// it, an arrival during that window read the controller as idle and
/// auto-joined a second call with no switch prompt at all.
bool callBusyElsewhere(VoiceFlags voice, String channelId) =>
    voice.channelId != null &&
    voice.channelId != channelId &&
    (voice.state == VoiceSessionState.connected ||
        voice.state == VoiceSessionState.connecting ||
        voice.joining);

/// The low-churn slice of [voiceControllerProvider]: mic, camera, deafen,
/// share, error and the rest of [VoiceState] minus the roster. A watcher only
/// rebuilds when one of these fields actually changes, so a join, leave,
/// mute or speaking flicker on [voiceParticipantsProvider] never reaches it.
final voiceFlagsProvider = Provider<VoiceFlags>(
  (ref) => ref.watch(voiceFlagsAtOnce),
);

/// [voiceFlagsProvider] for a listener that must hear a change with no frame
/// drawn, as under a window hidden to the tray: a derived provider waits for one.
final voiceFlagsAtOnce = voiceControllerProvider.select(VoiceFlags.from);

/// The call's channel for a listener that must hear the call end with no frame
/// drawn; see [voiceFlagsAtOnce].
final voiceChannelAtOnce = voiceControllerProvider.select((s) => s.channelId);

/// The high-churn slice of [voiceControllerProvider]: the live roster alone.
/// A watcher rebuilds on every join, leave, mute or speaking change - exactly
/// the noise [voiceFlagsProvider] exists to shield everything else from.
final voiceParticipantsProvider = Provider<List<VoiceParticipant>>(
  (ref) => ref.watch(voiceParticipantsAtOnce),
);

/// [voiceParticipantsProvider] for a listener that must hear a change with no
/// frame drawn; see [voiceFlagsAtOnce].
final voiceParticipantsAtOnce = voiceControllerProvider.select(
  (s) => s.participants,
);

/// The roster with every speaking flag cleared, so a surface that lays people
/// out rebuilds on a join, leave, mute or share, never on someone talking.
/// Tiles read their own ring from [participantSpeakingProvider].
final voiceSilentRosterProvider = Provider<List<VoiceParticipant>>(
  (ref) => ref
      .watch(
        voiceControllerProvider.select((s) => _SilentRoster(s.participants)),
      )
      .participants,
);

/// Whether [identity] is talking right now; only that tile's ring rebuilds.
final participantSpeakingProvider = Provider.family<bool, String>(
  (ref, identity) => ref.watch(
    voiceControllerProvider.select(
      (s) => s.participants.any((p) => p.identity == identity && p.isSpeaking),
    ),
  ),
);

class _SilentRoster {
  _SilentRoster(List<VoiceParticipant> all)
    : participants = [
        for (final p in all) p.isSpeaking ? p.copyWith(isSpeaking: false) : p,
      ];

  final List<VoiceParticipant> participants;

  @override
  bool operator ==(Object other) =>
      other is _SilentRoster && listEquals(other.participants, participants);

  @override
  int get hashCode => Object.hashAll(participants);
}

/// Your microphone as the native input gate reads it, about 20 times a
/// second in a call; never emits where the host has no gate.
final inputGateReadingProvider = StreamProvider.autoDispose<InputGateReading>(
  (ref) => ref.watch(voiceControllerProvider.notifier).input.inputGateReadings,
);

/// Your mic's level as the SFU reports it, for hosts with no input gate.
final localReportedLevelProvider = StreamProvider.autoDispose<double>(
  (ref) => ref.watch(voiceControllerProvider.notifier).input.localAudioLevels,
);

/// Where automatic sensitivity has put the gate threshold, as it moves.
final autoInputThresholdProvider = StreamProvider.autoDispose<double>((ref) {
  final lines = ref
      .watch(voiceControllerProvider.notifier)
      .input
      .autoInputThresholds;
  return lines.map((db) {
    unawaited(
      ref
          .read(voiceSettingsControllerProvider.notifier)
          .rememberLearnedThreshold(db),
    );
    return db;
  });
});

/// Your own mic's level, 0 to 1, for the dock's level bar; its own slice so
/// only that bar rebuilds when the level moves. From the input gate where
/// there is one, since the SFU's report lags by half a second.
final localMicLevelProvider = Provider<double>((ref) {
  if (ref.watch(voiceControllerProvider.notifier).input.supportsInputGate) {
    final ballistics = ref.watch(micLevelBallisticsProvider);
    final gate = ref.watch(inputGateReadingProvider).valueOrNull;
    // An unmeasured reading is a placeholder, so the SFU's report draws the bar.
    if (gate == null || gate.measured) {
      final raw = gate?.levelDb;
      final fraction = inputLevelFraction(
        ballistics.step(raw ?? kInputFloorDb),
      );
      // Twenty steps is as fine as the bar can show, and spares the rebuilds.
      return (fraction * 20).round() / 20;
    }
  }
  final reported = ref.watch(localReportedLevelProvider).valueOrNull ?? 0;
  return (reported * 20).round() / 20;
});

/// [voice]'s recap, but only when it belongs to [channelId]: `VoiceController`
/// is one instance for every channel, and an in-call error message has
/// already leaked this exact way into the wrong channel's preview.
CallRecap? recapForChannel(VoiceFlags voice, String channelId) =>
    voice.recap?.channelId == channelId ? voice.recap : null;
