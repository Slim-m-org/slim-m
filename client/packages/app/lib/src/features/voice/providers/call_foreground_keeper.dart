// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decides when Android's call foreground service runs, from the call's own
/// state, so every join, leave, drop, camera toggle and share reports alike.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

/// Whether the system lets a share go ahead.
enum ShareClearance {
  ready,

  /// The person said no to the capture.
  refused,

  /// The service that Android wants for a capture did not start.
  noService,
}

class CallForegroundKeeper {
  CallForegroundKeeper({
    CallService? service,
    Future<bool> Function()? requestCapturePermission,
    Future<void> Function()? requestNotifications,
    bool Function()? mayUpdate,
  }) : _mayUpdate = mayUpdate ?? (() => true),
       _service = service ?? CallService(),
       _requestCapture =
           requestCapturePermission ?? requestScreenCapturePermission,
       _requestNotifications = requestNotifications;

  final CallService _service;
  final Future<bool> Function() _requestCapture;
  final Future<void> Function()? _requestNotifications;
  final bool Function() _mayUpdate;

  bool _connected = false;
  bool _camera = false;
  bool _sharing = false;
  bool _shareStarting = false;
  bool _rejoining = false;
  bool _askedNotifications = false;

  void sessionState(VoiceSessionState s) {
    _connected = s == VoiceSessionState.connected;
    if (s == VoiceSessionState.idle || s == VoiceSessionState.failed) {
      _camera = false;
      _sharing = false;
      _shareStarting = false;
    }
    if (_connected) unawaited(_askNotificationsOnce());
    _push();
  }

  /// Whether a dropped call is being brought back, through which the service stays up.
  ///
  /// Android refuses to start it again from the background, and a call rejoined
  /// there without it has no microphone.
  void rejoining(bool pending) {
    if (_rejoining == pending) return;
    _rejoining = pending;
    _push();
  }

  /// The local participant's camera and share as the room reports them.
  void media({required bool camera, required bool sharing}) {
    _camera = camera;
    if (!_shareStarting) _sharing = sharing;
    _push();
  }

  /// Sends the state again, for a call that just became this account's own.
  void takeOver() {
    _service.forgetLast();
    _push();
  }

  /// Gets the capture consent and waits until the share service runs, both
  /// before `getDisplayMedia`, which Android refuses without them.
  Future<ShareClearance> beforeShare() async {
    if (!_service.isSupported) return ShareClearance.ready;
    if (!await _requestCapture()) return ShareClearance.refused;
    _shareStarting = true;
    _sharing = true;
    return await _update() ? ShareClearance.ready : ShareClearance.noService;
  }

  /// The share request finished, started or not.
  void shareSettled({required bool started}) {
    _shareStarting = false;
    _sharing = started;
    _push();
  }

  CallServiceState get _state => CallServiceState(
    call: _connected || _rejoining,
    camera: _connected && _camera,
    share: _connected && _sharing,
  );

  void _push() => unawaited(_update());

  /// The service is one per process: a keeper whose account is not in the call must not stop it.
  Future<bool> _update() async =>
      !_mayUpdate() || await _service.update(_state);

  Future<void> _askNotificationsOnce() async {
    final ask = _requestNotifications;
    if (ask == null || _askedNotifications || !_service.isSupported) return;
    _askedNotifications = true;
    try {
      await ask();
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not ask for the notification permission',
        error,
        stack,
      );
    }
  }
}
