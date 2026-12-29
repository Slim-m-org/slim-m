// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Lets a few callers through at a time.
library;

import 'dart:async';
import 'dart:collection';

/// A small counting semaphore: [acquire] resolves once a slot is free,
/// [release] frees one and hands it straight to the longest-waiting caller
/// (FIFO), so a caller that has been waiting is served before one that just
/// arrived.
class Semaphore {
  Semaphore(this._available);

  int _available;
  final Queue<Completer<void>> _waiting = Queue();

  Future<void> acquire() {
    if (_available > 0) {
      _available--;
      return Future.value();
    }
    final completer = Completer<void>();
    _waiting.add(completer);
    return completer.future;
  }

  void release() {
    final next = _waiting.isEmpty ? null : _waiting.removeFirst();
    if (next != null) {
      next.complete();
    } else {
      _available++;
    }
  }
}
