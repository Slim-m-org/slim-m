// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bounds how many upload sessions one client holds open at once.
library;

import 'dart:async';
import 'dart:collection';

import 'upload_source.dart';

/// Well under the server's per-user open session limit, so a message with many large files cannot hit it.
const kMaxConcurrentUploadSessions = 3;

/// A counting semaphore whose waiters leave the queue when their upload is cancelled.
class UploadSessionGate {
  UploadSessionGate({this.limit = kMaxConcurrentUploadSessions});

  final int limit;
  int _held = 0;
  final Queue<Completer<void>> _waiting = Queue();

  /// Runs [action] once a slot is free, and frees it afterwards.
  Future<T> run<T>(Future<T> Function() action,
      {UploadCancelToken? cancel}) async {
    await _acquire(cancel);
    try {
      return await action();
    } finally {
      _release();
    }
  }

  Future<void> _acquire(UploadCancelToken? cancel) async {
    cancel?.throwIfCancelled();
    if (_held < limit) {
      _held++;
      return;
    }
    final turn = Completer<void>();
    _waiting.add(turn);
    if (cancel != null) {
      unawaited(cancel.whenCancelled.then((_) {
        if (_waiting.remove(turn)) turn.completeError(const UploadCancelled());
      }));
    }
    await turn.future;
  }

  void _release() {
    if (_waiting.isEmpty) {
      _held--;
    } else {
      _waiting.removeFirst().complete();
    }
  }
}
