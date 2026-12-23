// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When the account host reads again what its launch could not.
library;

import 'dart:async';

import '../../../backoff.dart';
import 'account_resume_retry.dart';

const _backoff = Backoff(
  base: Duration(seconds: 2),
  cap: Duration(seconds: 60),
);

/// Runs [read] on a backoff and on each resume, for as long as [needed] says something is missing.
class AccountRestoreRetry {
  AccountRestoreRetry({required this.needed, required this.read});

  final bool Function() needed;
  final Future<void> Function() read;

  Timer? _timer;
  int _attempts = 0;
  bool _reading = false;
  AccountResumeRetry? _resume;

  void schedule() {
    _timer?.cancel();
    _timer = null;
    if (!needed()) {
      _resume?.stop();
      _resume = null;
      return;
    }
    _resume ??= AccountResumeRetry(() => unawaited(now()))..start();
    _timer = Timer(_backoff.delay(_attempts++), () => unawaited(now()));
  }

  Future<void> now() async {
    if (_reading || !needed()) return;
    _reading = true;
    try {
      await read();
    } finally {
      _reading = false;
      schedule();
    }
  }

  void dispose() {
    _timer?.cancel();
    _resume?.stop();
  }
}
