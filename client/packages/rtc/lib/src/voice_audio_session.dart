// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a call's audio sits next to the rest of the phone.
///
/// A DM call is a system call (CallKit, Telecom) and keeps the session the
/// system hands it. A voice channel is plain app audio: it may duck other
/// audio instead of stopping it, which LiveKit's defaults never do.
library;

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

// ignore_for_file: experimental_member_use

/// What the call joining wants of the audio session.
class CallAudioPlan {
  const CallAudioPlan({required this.systemCall, this.letOthersPlay = false});

  /// The plan of a call that asks for nothing: LiveKit's defaults.
  static const standard = CallAudioPlan(systemCall: true);

  /// Whether the call is reported to CallKit or Telecom, which own its session.
  final bool systemCall;

  /// Whether other apps' audio is ducked rather than stopped.
  final bool letOthersPlay;

  /// Whether this plan replaces LiveKit's session options.
  bool get sharesAudio => !systemCall && letOthersPlay;
}

/// The session options of a call that lets other audio play.
///
/// iOS keeps the voice-chat mode, and with it the system echo cancellation;
/// the speaker choice picks the mode the way LiveKit's own policy does.
/// Android asks for transient focus that may duck, and keeps the call mode.
/// LiveKit marks these options experimental, and `livekit_client` is pinned exactly.
lk.AudioSessionOptions sharedAudioOptions({required bool speakerPreferred}) =>
    lk.AudioSessionOptions.communication(
      apple: lk.AppleAudioSessionConfiguration(
        category: lk.AppleAudioCategory.playAndRecord,
        categoryOptions: const {
          lk.AppleAudioCategoryOption.allowBluetooth,
          lk.AppleAudioCategoryOption.allowBluetoothA2DP,
          lk.AppleAudioCategoryOption.allowAirPlay,
          lk.AppleAudioCategoryOption.duckOthers,
        },
        mode: speakerPreferred
            ? lk.AppleAudioMode.videoChat
            : lk.AppleAudioMode.voiceChat,
      ),
      android: const lk.AndroidAudioSessionConfiguration(
        audioMode: lk.AndroidAudioMode.inCommunication,
        manageAudioFocus: true,
        focusMode: lk.AndroidAudioFocusMode.gainTransientMayDuck,
        streamType: lk.AndroidAudioStreamType.voiceCall,
        usageType: lk.AndroidAudioAttributesUsageType.voiceCommunication,
        contentType: lk.AndroidAudioAttributesContentType.speech,
      ),
    );

/// LiveKit's process-wide audio manager, so tests can stand in.
abstract interface class AudioSessionPort {
  bool get speakerPreferred;

  /// Applies [options] and takes the session over from LiveKit.
  Future<void> take(lk.AudioSessionOptions options);

  /// Activates the session again with the options already in force.
  Future<void> reactivate();

  /// Ends any focus or ducking this call held; true when LiveKit's defaults still wait to be restored.
  Future<bool> release();

  /// Puts LiveKit's own options and management back.
  Future<void> restoreStandard();
}

class LiveKitAudioSessionPort implements AudioSessionPort {
  @override
  bool get speakerPreferred =>
      lk.AudioManager.instance.isSpeakerOutputPreferred;

  @override
  Future<void> take(lk.AudioSessionOptions options) =>
      lk.AudioManager.instance.setAudioSessionOptions(options);

  @override
  Future<void> reactivate() =>
      lk.AudioManager.instance.setSpeakerOutputPreferred(
        lk.AudioManager.instance.isSpeakerOutputPreferred,
        force: lk.AudioManager.instance.isSpeakerOutputForced,
      );

  /// Android restarts its focus whenever management goes back to automatic, so it waits for the next join.
  @override
  Future<bool> release() async {
    await lk.AudioManager.instance.deactivateAudioSession();
    if (lk.lkPlatformIs(lk.PlatformType.android)) return true;
    await restoreStandard();
    return false;
  }

  @override
  Future<void> restoreStandard() async {
    final manager = lk.AudioManager.instance;
    // LiveKit keeps the last options, and a DM call after this one must not inherit them.
    if (lk.lkPlatformIs(lk.PlatformType.android)) {
      await manager.setAudioSessionOptions(
        const lk.AudioSessionOptions.communication(),
      );
    }
    await manager.setAudioSessionManagementMode(
      lk.AudioSessionManagementMode.automatic,
    );
  }
}

/// Applies a [CallAudioPlan] around one call: before it connects, and after it disconnects.
class VoiceAudioSession {
  VoiceAudioSession({AudioSessionPort? port, bool? mobile})
      : _port = port ?? LiveKitAudioSessionPort(),
        _mobile = mobile ?? lk.lkPlatformIsMobile();

  final AudioSessionPort _port;
  final bool _mobile;
  bool _taken = false;
  int _epoch = 0;

  /// Whether the last call left LiveKit's options to restore; process-wide, like LiveKit's manager.
  static bool _owesRestore = false;

  /// The session of the call now up, for a speaker change to reach.
  static VoiceAudioSession? _live;

  /// Whether this call replaced LiveKit's options and has not given them back.
  bool get taken => _taken;

  /// The hand-back still running, process-wide like the session itself: a join waits for it.
  static Future<void> _handingBack = Future<void>.value();

  /// A native deactivate that never returns must not keep a leave open, or later calls from joining.
  static const _handBackWait = Duration(seconds: 3);

  /// Names the call now up: an [end] for an earlier call, run late, passes this one by.
  int get epoch => _epoch;

  /// Before the room connects. A failure leaves LiveKit's own session in force.
  Future<void> begin(CallAudioPlan plan) async {
    _epoch++;
    await _handingBack.timeout(_handBackWait, onTimeout: () {});
    if (_taken) await end();
    if (!_mobile) return;
    if (!plan.sharesAudio) return _restoreIfOwed();
    try {
      await _port.take(
        sharedAudioOptions(speakerPreferred: _port.speakerPreferred),
      );
      _taken = true;
      _owesRestore = false;
      _live = this;
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not let other audio keep playing in the call', error, stack);
      await end();
    }
  }

  Future<void> _restoreIfOwed() async {
    if (!_owesRestore) return;
    try {
      await _port.restoreStandard();
      _owesRestore = false;
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not put the default audio session back', error, stack);
    }
  }

  /// After the room disconnects, or when a join failed; [owner] is the [epoch] of the call ending, and a newer call keeps the session.
  Future<void> end({int? owner}) async {
    if (!_taken || (owner != null && owner != _epoch)) return;
    _taken = false;
    if (identical(_live, this)) _live = null;
    await (_handingBack = _handBack()).timeout(_handBackWait, onTimeout: () {});
  }

  Future<void> _handBack() async {
    try {
      _owesRestore = await _port.release();
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice, 'Could not hand the audio session back', error, stack);
    }
  }

  /// The loudspeaker choice changed: iOS reads it from the session mode, which only a new apply changes.
  static Future<void> speakerChanged() async => _live?._reapply();

  Future<void> _reapply() async {
    if (!_taken) return;
    try {
      await _port.take(
        sharedAudioOptions(speakerPreferred: _port.speakerPreferred),
      );
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice, 'Could not move the call audio', error, stack);
    }
  }

  /// A phone call or alarm let go of the session: puts the call's own back.
  Future<void> resumeAfterInterruption() async {
    if (!_mobile) return;
    if (_taken) return _reapply();
    try {
      await _port.reactivate();
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice,
          'Could not bring the call audio back after an interruption',
          error,
          stack);
    }
  }
}
