// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Holds a first publish back while a full restart still has to publish again; see docs/voice-input-gate.md.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;

/// livekit publishes again whatever it finds once the restart is through, so a
/// track published just before that is asked for twice and then taken away.
class RestartWait {
  RestartWait({required this.rebuilding});

  /// Whether the engine still works on the restart, media included.
  final bool Function() rebuilding;

  /// How many seconds the republish may take once the engine is done; one that failed is never announced.
  static const _republish = 5;

  /// Ends the wait whatever the engine says; its own attempts give up sooner.
  static const _longest = Duration(minutes: 5);

  /// A full restart is under way.
  bool get running => _running;
  bool _running = false;

  /// Completes with whether the call goes on.
  Completer<bool>? _over;
  Timer? _limit;
  Timer? _deadline;
  int _waiting = 0;

  void onRoomEvent(lk.RoomEvent event) {
    switch (event) {
      case lk.RoomReconnectingEvent():
        _running = true;
        _limit?.cancel();
        _over ??= Completer<bool>();
        _deadline ??= Timer(_longest, () => _finish(goesOn: true));
      case lk.RoomConnectedEvent() when _running:
        _countRepublish();
      case lk.RoomReconnectedEvent():
        _running = false;
        _finish(goesOn: true);
      case lk.RoomDisconnectedEvent():
        _running = false;
        _finish(goesOn: false);
      default:
    }
  }

  /// The server is reached before the media is, so the seconds count only once the engine is done.
  void _countRepublish() {
    var left = _republish;
    _limit?.cancel();
    _limit = Timer.periodic(const Duration(seconds: 1), (_) {
      left = rebuilding() ? _republish : left - 1;
      if (left <= 0) _finish(goesOn: true);
    });
  }

  void _finish({required bool goesOn}) {
    _limit?.cancel();
    _deadline?.cancel();
    _deadline = null;
    _over?.complete(goesOn);
    _over = null;
  }

  /// Whether the republish is still to come.
  bool get pending => _over != null;

  /// Whether an ask is held back by [wait].
  bool get awaited => _waiting > 0;

  /// Returns whether there is still a call to publish to.
  Future<bool> wait() async {
    _waiting++;
    final goesOn = await (_over?.future ?? Future.value(true));
    _waiting--;
    return goesOn;
  }

  /// Ends every [wait] early, and returns once those asks have finished.
  Future<void> giveUp() async {
    _over?.complete(true);
    _over = Completer<bool>();
    await Future<void>.delayed(Duration.zero);
  }
}
