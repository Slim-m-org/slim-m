// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bridges a voice call's lifecycle to iOS CallKit and Android Telecom.
///
/// A call joined from this app's own UI never reaches `CXProvider` unless
/// something tells it to: `VoipCallHandler.swift`'s reporting only ever runs
/// from an inbound VoIP push, so a call started from a tap on Join gets none
/// of the background execution grant CallKit gives a call it holds. This
/// channel is the missing half of https://github.com/NC1107/slim-m/issues/212
/// - the native side (`VoiceCallReporter.swift`) requests a
/// `CXStartCallAction`, reports it connecting and then connected, and reports
/// it ended; a hangup from the system call UI comes back the other way as
/// [endCallRequests].
///
/// Only a DM call is reported (`direct`); a voice channel is plain app audio
/// that the native side leaves alone, and gets lock-screen controls instead
/// (see [CallPresentation]). The rule lives in [isSystemCall].
///
/// `docs/research/appstore.md` and its adversarial review already ruled out
/// `UIBackgroundModes: audio` as a shortcut for this: it is a named App Store
/// 2.5.4 rejection risk when used to keep a call alive rather than for
/// genuine continuous playback. `voip` plus an actually-reported CallKit call
/// is the compliant path, and CallKit itself is what grants the execution,
/// which is the entire point of reporting the call at all.
library;

import 'dart:async';

import 'package:flutter/services.dart';

import 'call_presentation.dart';
import 'call_system_event.dart';
import 'host_platform.dart';
import 'method_channel_hub.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

const _channelName = 'top.npcserver.slimm/call_lifecycle';

/// `AVAudioSession.InterruptionType.ended` and `.shouldResume` as iOS reports them.
const _interruptionEnded = 0;
const _shouldResume = 1;

/// A clean no-op everywhere but iOS and Android. On Android the native side
/// (`CallLifecycleBridge.kt`) keeps one self-managed Telecom call in step with
/// the room, so another call knows slim-m is busy and can end it.
class CallLifecycleChannel {
  CallLifecycleChannel({MethodChannel? channel, bool? isIOS, bool? isAndroid})
      : _channel = channel ?? const MethodChannel(_channelName),
        _isIOS = isIOS ?? isIOSHost,
        _isAndroid = isAndroid ?? isAndroidHost {
    // Guarded, or a plain test needs a binary messenger just to construct this.
    if (_native) _calls = MethodChannelHub.of(_channel).calls.listen(_onCall);
  }

  final MethodChannel _channel;
  final bool _isIOS;
  final bool _isAndroid;

  /// Both platforms report the call to the system; only iOS can read an audio session.
  bool get _native => _isIOS || _isAndroid;
  final _endCalls = StreamController<void>.broadcast();
  final _systemEvents = StreamController<String>.broadcast();
  final _muteRequests = StreamController<bool>.broadcast();
  final _controls = StreamController<CallControl>.broadcast();
  final _interruptionEnds = StreamController<bool>.broadcast();
  StreamSubscription<MethodCall>? _calls;
  String? _reportedCallId;
  bool _systemCall = false;
  CallPresentation? _presented;

  /// Fires whenever the system call UI ends this call (Dynamic Island, the
  /// lock screen, and so on). CallKit has already told the native side and
  /// fulfilled its own action by the time this arrives, so a listener's job
  /// is only to leave the room, never to decide whether the hangup happens.
  Stream<void> get endCallRequests => _endCalls.stream;

  /// Each CallKit step and its result, and every interruption or route
  /// change of the shared audio session, as a line for the call's
  /// diagnostics; see [describeCallSystemEvent]. Only records, never acts.
  Stream<String> get systemEvents => _systemEvents.stream;

  /// The system call UI, AirPods or CarPlay asked to mute (true) or unmute (false) the call.
  Stream<bool> get muteRequests => _muteRequests.stream;

  /// A button pressed on the lock screen or in the notification shade.
  Stream<CallControl> get controls => _controls.stream;

  /// A phone call or alarm let go of the audio session; true when iOS says to resume.
  Stream<bool> get interruptionEnds => _interruptionEnds.stream;

  void _onCall(MethodCall call) {
    switch (call.method) {
      case 'endCall':
        if (!_endCalls.isClosed) _endCalls.add(null);
      case 'muteRequest':
        final args = call.arguments;
        final muted = args is Map ? args['muted'] : null;
        if (muted is bool && !_muteRequests.isClosed) _muteRequests.add(muted);
      case 'callControl':
        final args = call.arguments;
        final control =
            CallControl.fromWire(args is Map ? args['action'] : null);
        if (control != null && !_controls.isClosed) _controls.add(control);
      case 'callEvent':
        final args = call.arguments;
        _noteInterruption(args);
        final line = args is Map ? describeCallSystemEvent(args) : null;
        if (line != null && !_systemEvents.isClosed) _systemEvents.add(line);
    }
  }

  void _noteInterruption(Object? event) {
    if (event is! Map || event['kind'] != 'interruption') return;
    if (event['type'] != _interruptionEnded || _interruptionEnds.isClosed) {
      return;
    }
    final options = event['options'];
    _interruptionEnds.add(options is int && options & _shouldResume != 0);
  }

  /// The shared audio session right now as one phrase, or null off iOS or
  /// on a build whose native side cannot read it; see [describeAudioSession].
  Future<String?> audioSessionLine() async {
    if (!_isIOS) return null;
    try {
      final session = await _channel.invokeMethod<Map<Object?, Object?>>(
        'audioSession',
      );
      return session == null ? null : describeAudioSession(session);
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(LogTag.voice, 'No audio session read', error, stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.voice, 'No audio session reader', error, stack);
    }
    return null;
  }

  /// Reports a call this app's own UI joined, so CallKit grants it the same
  /// background execution an inbound VoIP push already gets.
  ///
  /// [callId] must be a UUID string; slim-m channel ids already are one, so
  /// the channel being joined is reused rather than minting a second id this
  /// side would have to keep in step with the native one.
  Future<void> callStarted({
    required String callId,
    required String displayName,
    bool direct = false,
  }) async {
    if (!_native) return;
    _reportedCallId = callId;
    _systemCall = isSystemCall(direct: direct);
    try {
      await _channel.invokeMethod<void>('callStarted', {
        'callId': callId,
        'displayName': displayName,
        'direct': direct,
      });
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice,
          'The system call screen is not available; the call itself is unaffected',
          error,
          stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.voice, 'Could not tell the system a call started',
          error, stack);
      // As above: a build with no native handler for this channel.
    }
  }

  /// The room actually connected, following [callStarted].
  Future<void> callConnected() async {
    final callId = _reportedCallId;
    if (!_native || callId == null) return;
    try {
      await _channel.invokeMethod<void>('callConnected', {'callId': callId});
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice,
          'The system call screen is not available; the call itself is unaffected',
          error,
          stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not tell the system a call connected', error, stack);
      // As above.
    }
  }

  /// The app muted or unmuted the microphone, so the system call UI agrees.
  Future<void> callMuted({required bool muted}) async {
    if (!_isIOS || _reportedCallId == null || !_systemCall) return;
    try {
      await _channel.invokeMethod<void>('callMuted', {'muted': muted});
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'The system call screen could not show the mute state', error, stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not tell the system the call was muted', error, stack);
    }
  }

  /// The call this instance reported ended, from this side. Sends nothing
  /// when it reported none, and names the call so a stale end cannot close
  /// another account's call.
  Future<void> callEnded() async {
    final callId = _reportedCallId;
    if (!_native || callId == null) return;
    _reportedCallId = null;
    _presented = null;
    try {
      await _channel.invokeMethod<void>('callEnded', {'callId': callId});
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice,
          'The system call screen is not available; nothing to end',
          error,
          stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice, 'Could not tell the system a call ended', error, stack);
      // As above.
    }
  }

  /// Draws the live call on the lock screen and in the notification shade;
  /// null takes it down. A repeat sends nothing, and a DM call on iOS keeps
  /// the CallKit screen instead.
  Future<void> present(CallPresentation? presentation) async {
    if (!_native || _reportedCallId == null) return;
    if (!presentsCallControls(isIOS: _isIOS, direct: _systemCall)) return;
    if (presentation == _presented) return;
    _presented = presentation;
    try {
      await _channel.invokeMethod<void>(
        presentation == null ? 'callPresentationEnded' : 'callPresentation',
        presentation?.toMap(),
      );
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'The lock screen controls are not available', error, stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'This build has no lock screen call controls', error, stack);
    }
  }

  void dispose() {
    unawaited(_calls?.cancel());
    unawaited(_controls.close());
    unawaited(_interruptionEnds.close());
    unawaited(_endCalls.close());
    unawaited(_systemEvents.close());
    unawaited(_muteRequests.close());
  }
}
