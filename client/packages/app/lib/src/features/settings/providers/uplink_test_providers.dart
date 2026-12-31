// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The kept uplink measurements, `GET /space/uplink-test`, and the one that runs now.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/live_events.dart';
import '../../../providers/session_scope.dart';

final uplinkTestsProvider = FutureProvider.autoDispose<List<api.UplinkTest>>(
  (ref) => rereadFailedOnLive(ref).watch(apiProvider).fetchUplinkTests(),
);

/// Whether a measurement runs. It takes a while, so leaving the page neither forgets it nor loses its result.
class UplinkRun extends Notifier<bool> {
  @override
  bool build() {
    followSession(ref);
    return false;
  }

  Future<void> start() async {
    final isSamePerson = sameSessionCheck(ref);
    state = true;
    try {
      await ref.read(apiProvider).runUplinkTest();
    } finally {
      if (isSamePerson()) {
        ref.invalidate(uplinkTestsProvider);
        state = false;
      }
    }
  }
}

final uplinkRunProvider = NotifierProvider<UplinkRun, bool>(UplinkRun.new);
