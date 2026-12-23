// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One run for a burst of asks: when they stop, or at [limit] if they never do.
library;

import 'dart:async';

class SettlingTimer {
  SettlingTimer(this._run, {required this.delay, required this.limit});

  final void Function() _run;
  final Duration delay;
  final Duration limit;

  Timer? _settle;
  Timer? _limit;
  bool _disposed = false;

  void schedule() {
    if (_disposed) return;
    _settle?.cancel();
    _settle = Timer(delay, _fire);
    _limit ??= Timer(limit, _fire);
  }

  void _fire() {
    _cancel();
    _run();
  }

  void _cancel() {
    _settle?.cancel();
    _limit?.cancel();
    _settle = null;
    _limit = null;
  }

  void dispose() {
    _disposed = true;
    _cancel();
  }
}
