// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Somebody talking in one Space's call while they look at another went away
/// there after ten minutes: each Space only knew of a call of its own.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/presence_activity_reporter.dart';

import 'account_host_harness.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a call in one Space keeps the person present in the other', () async {
    final h = AccountHarness(
      extraOverrides: [systemIdleProvider.overrideWithValue(null)],
    );
    addTearDown(h.dispose);
    await h.seed(_a, user: 'ann', active: true);
    await h.seed(_b, user: 'ann');
    await h.boot();
    await h.host.switchTo(_b);
    final inB = h.host
        .runtimeFor(_b)!
        .container
        .read(presenceActivityReporterProvider);
    expect(inB.here(), isFalse, reason: 'untouched and in no call');

    h.host.runtimeFor(_a)!.container.read(testCallProvider.notifier).state =
        connectedCall;
    await pumpEventQueueTimes();
    expect(inB.here(), isTrue);
  });
}
