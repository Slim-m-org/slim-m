// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Resends unsent messages after a send could not reach the server.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/providers.dart';
import '../../../sync/providers/reconnect_backoff.dart';
import 'failed_send_retry.dart';

/// A send that failed on a socket that stayed up has no reconnect to ride, so this retries on its own backoff.
/// Each pass resends under the original id, and a pass that fails again re-arms it through [request].
class FailedSendResender {
  FailedSendResender({required this.resend, ReconnectBackoff? backoff})
    : _backoff = backoff ?? ReconnectBackoff();

  final Future<void> Function() resend;
  final ReconnectBackoff _backoff;
  Timer? _timer;
  bool _disposed = false;

  /// Arms one pass after the next backoff delay; a pass already armed is enough.
  void request() {
    if (_disposed || (_timer?.isActive ?? false)) return;
    _timer = Timer(_backoff.next(), _pass);
  }

  Future<void> _pass() async {
    try {
      await resend();
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.sync,
        'Could not resend unsent messages',
        error,
        stack,
      );
    }
    if (!(_timer?.isActive ?? false)) _backoff.reset();
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}

/// One backoff second for [failedSendResenderProvider]; a test shrinks it.
final failedSendResendStepProvider = Provider<Duration>(
  (_) => const Duration(seconds: 1),
);

final failedSendResenderProvider = Provider<FailedSendResender>((ref) {
  final step = ref.watch(failedSendResendStepProvider);
  // The container's read, not this provider's: a send that fails again reads this provider to re-arm it.
  final read = ref.container.read;
  final resender = FailedSendResender(
    backoff: ReconnectBackoff(step: step, jitterMs: step.inMilliseconds),
    resend: () async {
      final store = await read(storeProvider.future);
      await retryFailedSends(
        read,
        store,
        isCurrent: () => read(sessionProvider).isSignedIn,
        transportOnly: true,
      );
    },
  );
  ref.onDispose(resender.dispose);
  return resender;
});
