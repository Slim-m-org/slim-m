// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Signing a trial account out from the server switcher asks the trial question first,
/// the same as Settings > Sign out, because it has no password to come back with.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/widgets/account_switcher.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'account_host_harness.dart';
import 'account_switcher_support.dart';

const _first = 'https://first.example';
const _second = 'https://second.example';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(pumpEventQueueTimes);
  }
  await tester.pump();
}

Future<AccountHarness> _askedOnTrial(WidgetTester tester) async {
  final h = await twoServers(
    tester,
    extraOverrides: [
      meProvider.overrideWith(
        (ref) async => const api.Me(
          id: 'bea',
          username: 'bea',
          displayName: 'Bea',
          createdAt: 0,
          permissions: 0,
          trial: true,
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    HostRoot(
      host: h.host,
      child: const Padding(
        padding: EdgeInsets.all(16),
        child: AccountSwitcherTrigger(child: Text('Home')),
      ),
    ),
  );
  await tester.tap(find.byKey(AccountSwitcherTrigger.triggerKey));
  await _settle(tester);
  await tester.tap(find.bySemanticsLabel('Sign out of Second'));
  await _settle(tester);
  return h;
}

void main() {
  testWidgets('says a trial account cannot be signed back into', (
    tester,
  ) async {
    final h = await _askedOnTrial(tester);

    expect(find.text('Sign out of a trial account?'), findsOneWidget);
    expect(h.host.accounts, hasLength(2));
  });

  testWidgets('Cancel keeps the trial account signed in', (tester) async {
    final h = await _askedOnTrial(tester);

    await tester.tap(find.text('Cancel'));
    await _settle(tester);

    expect(h.host.accounts.map((r) => r.account!.origin), [_first, _second]);
    expect(h.deletedTrials, isEmpty);
  });

  testWidgets('Delete it now deletes the trial account on its server', (
    tester,
  ) async {
    final h = await _askedOnTrial(tester);

    await tester.tap(find.text('Delete it now'));
    await _settle(tester);

    expect(h.deletedTrials, [_second]);
    expect(h.host.accounts.map((r) => r.account!.origin), [_first]);
  });
}
