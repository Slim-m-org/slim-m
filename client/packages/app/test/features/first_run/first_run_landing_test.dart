// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A new member lands in the conversation, once, as soon as the channels are
/// there, and never against where they went themselves.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';

import 'first_run_harness.dart';

Future<FirstRunRig> _arrive(
  WidgetTester tester, {
  Duration accountAge = const Duration(minutes: 5),
}) => pumpFirstRun(tester, openSetup: false, accountAge: accountAge);

Future<void> _sync(WidgetTester tester, FirstRunRig rig) async {
  rig.container.read(initialSyncCompleteProvider.notifier).state = true;
  await settle(tester);
}

void main() {
  testWidgets('they wait for the first sync, then are in the channel', (
    tester,
  ) async {
    final rig = await _arrive(tester);
    expect(find.text('Skip setup'), findsNothing);
    expect(find.text('shell'), findsOneWidget);

    await _sync(tester, rig);

    expect(find.text('channel:general'), findsOneWidget);
    final state = rig.container.read(firstRunControllerProvider);
    expect((state.landing, state.offered), (false, true));
  });

  testWidgets('going back to the home afterwards stays there', (tester) async {
    final rig = await _arrive(tester);
    await _sync(tester, rig);
    GoRouter.of(tester.element(find.text('channel:general'))).go('/');
    await settle(tester);
    expect(find.text('shell'), findsOneWidget);
  });

  testWidgets('a channel they opened themselves is left alone', (tester) async {
    final rig = await _arrive(tester);
    GoRouter.of(tester.element(find.text('shell'))).go(Routes.channel('busy'));
    await settle(tester);
    await _sync(tester, rig);
    expect(find.text('channel:busy'), findsOneWidget);
  });

  testWidgets('somebody who was here before is taken nowhere', (tester) async {
    final rig = await _arrive(tester, accountAge: const Duration(days: 4));
    await _sync(tester, rig);
    expect(find.text('shell'), findsOneWidget);
  });
}
