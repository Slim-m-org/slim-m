// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Holds a first publish back while a full restart still has to publish again; see docs/voice-input-gate.md.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;

/// livekit publishes again whatever it finds once the restart is through, so a
/// track published just before that is asked for twice and then taken away.
class RestartWait {
  /// How long the republish may take once the server is reached; one that failed is never announced.
  static const _republish = Duration(seconds: 5);

  /// A full restart is under way.
  bool get running => _running;
  bool _running = false;

  Completer<void>? _over;
  Timer? _limit;
  int _waiting = 0;

  void onRoomEvent(lk.RoomEvent event) {
    switch (event) {
      case lk.RoomReconnectingEvent():
        _running = true;
        _limit?.cancel();
        _over ??= Completer<void>();
      case lk.RoomConnectedEvent() when _running:
        _limit?.cancel();
        _limit = Timer(_republish, _finish);
      case lk.RoomReconnectedEvent() || lk.RoomDisconnectedEvent():
        reset();
      default:
    }
  }

  /// The restart is through, or the call it belonged to ended.
  void reset() {
    _running = false;
    _finish();
  }

  void _finish() {
    _limit?.cancel();
    _over?.complete();
    _over = null;
  }

  /// Whether the republish is still to come.
  bool get pending => _over != null;

  /// Whether an ask is held back by [wait].
  bool get awaited => _waiting > 0;

  Future<void> wait() async {
    _waiting++;
    await _over?.future;
    _waiting--;
  }

  /// Ends every [wait] early, and returns once those asks have finished.
  Future<void> giveUp() async {
    _over?.complete();
    _over = Completer<void>();
    await Future<void>.delayed(Duration.zero);
  }
}
