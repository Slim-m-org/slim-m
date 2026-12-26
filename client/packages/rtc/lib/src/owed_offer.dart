// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sending the offer livekit parked behind an answer that had already arrived (see decision 0075).
library;

import 'dart:async';

/// After each negotiation request, finds the offer livekit still owes the server.
class OwedOfferWatch {
  OwedOfferWatch({
    required this.parked,
    required this.answered,
    required this.send,
    this.interval = const Duration(milliseconds: 50),
    this.window = const Duration(seconds: 5),
    this.slowInterval = const Duration(seconds: 1),
  });

  /// Whether livekit is holding an offer back until an answer arrives.
  final bool Function() parked;

  /// Whether the signal connection is live and no answer is outstanding.
  final Future<bool> Function() answered;
  final void Function() send;
  final Duration interval;

  /// How long after a request an offer may still be parked.
  final Duration window;

  /// The pace once [window] has passed and the answer is still out, which a stalled server can make last for the rest of the call.
  final Duration slowInterval;

  Timer? _timer;
  int _ticksLeft = 0;
  bool _waitingSlowly = false;

  void watch() {
    _openWindow();
    if (_waitingSlowly) cancel();
    _timer ??= Timer(interval, _check);
  }

  void _openWindow() =>
      _ticksLeft = window.inMicroseconds ~/ interval.inMicroseconds;

  Future<void> _check() async {
    final mine = _timer;
    _waitingSlowly = false;
    if (_ticksLeft > 0) _ticksLeft--;
    // The answer may have been applied, and the offer sent, during the wait.
    if (parked() && await answered() && identical(mine, _timer) && parked()) {
      send();
      // The offer just sent can be parked and lost in its turn.
      _openWindow();
    }
    if (!identical(mine, _timer)) return;
    _waitingSlowly = _ticksLeft == 0 && parked();
    _timer = _ticksLeft > 0 || _waitingSlowly
        ? Timer(_waitingSlowly ? slowInterval : interval, _check)
        : null;
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _waitingSlowly = false;
  }
}
