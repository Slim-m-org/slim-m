// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the connection is just being made or checked, so a waking app reads
/// what it shows once, when the socket can no longer miss a change to it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'sync_status.dart';

/// How long a read may be held back for the connection; what is on screen must be right soon after waking.
const syncSettleLimit = Duration(seconds: 2);

/// True while a connect runs, or a socket that may have died in its sleep is asked.
///
/// Without a limit of its own: whoever waits for it waits [syncSettleLimit] at most.
final syncSettlingProvider = NotifierProvider<SyncSettling, bool>(
  SyncSettling.new,
);

class SyncSettling extends Notifier<bool> {
  @override
  bool build() => false;

  void begin() => state = true;

  /// On going live only after the resync signal, which the held reads go out on.
  void end() => state = false;
}

final _heldBack = Expando<bool>();

/// Whether a read of [ref] waits in [syncSettled], so it is not made yet.
bool isHeldBack(Ref ref) => _heldBack[ref] ?? false;

/// Waits until going live would no longer repeat a read made now.
///
/// Going live never completes it. That is for a provider that watches
/// [syncResyncProvider], or a reader with a resync of its own: the read is made
/// again there, and the one that waited here is not made at all.
Future<void> syncSettled(Ref ref) {
  if (!ref.read(syncSettlingProvider)) return Future.value();
  final resyncs = ref.read(syncResyncProvider);
  final settled = Completer<void>();
  late final ProviderSubscription<bool> waiting;
  Timer? limit;
  _heldBack[ref] = true;
  void stop() {
    limit?.cancel();
    _heldBack[ref] = false;
    waiting.close();
    if (ref.read(syncResyncProvider) == resyncs) settled.complete();
  }

  void start() => limit = Timer(syncSettleLimit, stop);
  start();
  waiting = ref.listen(syncSettlingProvider, (_, settling) {
    if (!settling) stop();
  });
  // A provider nobody watches any more waits without a limit until it is watched again or gone.
  ref.onCancel(() => limit?.cancel());
  ref.onResume(() {
    if (!settled.isCompleted && ref.read(syncSettlingProvider)) start();
  });
  ref.onDispose(() {
    limit?.cancel();
    _heldBack[ref] = false;
  });
  return settled.future;
}
