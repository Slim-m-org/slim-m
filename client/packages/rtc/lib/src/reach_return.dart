// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Notices the call's host answering again, so a repair need not wait out its pause.
library;

import 'dart:async';

import 'guarded_connectivity.dart' show HostReach;
import 'host_reach.dart';

/// [canReachHost] without a line in the debug log each time the host is silent.
Future<bool> quietReach(Uri url, Duration timeout) =>
    canReachHost(url, timeout, log: false);

/// Asks every [every] whether a host answers, and tells once it does after it did not.
///
/// A host that answers at once was never gone, so a server that turns the call
/// away keeps being asked at livekit's pace.
class ReachReturn {
  ReachReturn(
    this.onReturn, {
    this.reach = quietReach,
    this.every = const Duration(seconds: 1),
  });

  final void Function() onReturn;
  final HostReach reach;
  final Duration every;
  int _generation = 0;

  Future<void> watch(Uri url) async {
    final mine = ++_generation;
    var wasGone = false;
    while (mine == _generation) {
      final pause = Future<void>.delayed(every);
      final answers = await reach(url, every);
      if (mine != _generation) return;
      if (answers) {
        if (wasGone) onReturn();
        return;
      }
      wasGone = true;
      await pause;
    }
  }

  void cancel() => _generation++;
}
