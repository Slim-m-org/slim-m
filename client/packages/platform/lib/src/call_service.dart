// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Android's foreground service for a live call and for screen sharing.
///
/// Without it Android silences the microphone and stops screen capture once
/// the app is backgrounded; the service also owns the ongoing-call
/// notification. Rides the same native plugin as [CallNotifications].
library;

import 'package:flutter/services.dart';

import 'host_platform.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

const _channelName = 'top.npcserver.slimm/calls';

/// What the service should currently cover; all false means stopped.
class CallServiceState {
  const CallServiceState({
    this.call = false,
    this.camera = false,
    this.share = false,
  });

  final bool call;
  final bool camera;
  final bool share;

  bool get active => call || share;

  @override
  bool operator ==(Object other) =>
      other is CallServiceState &&
      other.call == call &&
      other.camera == camera &&
      other.share == share;

  @override
  int get hashCode => Object.hash(call, camera, share);

  @override
  String toString() =>
      'CallServiceState(call: $call, camera: $camera, share: $share)';
}

/// A clean no-op everywhere but Android.
class CallService {
  CallService({MethodChannel? channel, bool? isAndroid})
      : _channel = channel ?? const MethodChannel(_channelName),
        _isAndroid = isAndroid ?? isAndroidHost;

  final MethodChannel _channel;
  final bool _isAndroid;
  CallServiceState? _last = const CallServiceState();
  Future<bool> _answer = Future.value(true);

  bool get isSupported => _isAndroid;

  /// Makes the next [update] send even when it repeats the last state.
  void forgetLast() => _last = const CallServiceState();

  /// Moves the service to [state], starting or stopping it as needed; a
  /// repeat of the last state sends nothing, and a start that failed is retried.
  ///
  /// False when it could not. With [CallServiceState.share] the answer comes
  /// once the service may capture the screen, or never will.
  Future<bool> update(CallServiceState state) {
    if (!_isAndroid || state == _last) return _answer;
    _last = state;
    return _answer = _send(state);
  }

  Future<bool> _send(CallServiceState state) async {
    // What the service holds after a failure is unknown, so any state is sent next.
    void retryNext() {
      if (_last == state) _last = null;
    }

    try {
      final started = await _channel.invokeMethod<bool>('updateCallService', {
        'call': state.call,
        'camera': state.camera,
        'share': state.share,
      });
      if (started != false) return true;
      retryNext();
    } on PlatformException catch (error, stack) {
      retryNext();
      AppLog.swallowed(LogTag.voice,
          'Could not update the call foreground service', error, stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'This build has no call foreground service', error, stack);
      return true;
    }
    return false;
  }
}
