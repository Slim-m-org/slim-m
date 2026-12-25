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
  });

  /// Whether livekit is holding an offer back until an answer arrives.
  final bool Function() parked;

  /// Whether the signal connection is live and no answer is outstanding.
  final Future<bool> Function() answered;
  final void Function() send;
  final Duration interval;

  /// How long after a request an offer may still be parked.
  final Duration window;

  Timer? _timer;
  int _ticksLeft = 0;

  void watch() {
    _ticksLeft = window.inMicroseconds ~/ interval.inMicroseconds;
    _timer ??= Timer(interval, _check);
  }

  Future<void> _check() async {
    final mine = _timer;
    if (parked()) {
      // The answer may have been applied, and the offer sent, during the wait.
      if (await answered() && identical(mine, _timer) && parked()) send();
    } else {
      _ticksLeft--;
    }
    if (!identical(mine, _timer)) return;
    _timer = _ticksLeft > 0 ? Timer(interval, _check) : null;
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
