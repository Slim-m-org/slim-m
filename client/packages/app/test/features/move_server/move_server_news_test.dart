// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The news of a copy above the shell: for the owner alone, until it was seen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/move_server/widgets/move_server_news_banner.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart';

Future<MoveWorld> _pump(WidgetTester tester, {bool owner = true}) async {
  final world = MoveWorld()
    ..import = importJson('running', {
      'finished_at': DateTime.now().millisecondsSinceEpoch,
    });
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) =>
            const MoveServerNewsHost(child: Scaffold(body: Text('shell'))),
      ),
      GoRoute(
        path: Routes.adminMoveServer,
        builder: (_, _) => const Text('the page of the copy'),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        roleLadderProvider.overrideWithValue(
          RoleLadder(permissions: 0, isOwner: owner),
        ),
        apiProvider.overrideWith((ref) {
          final client = testApi((request) async => world.answer(request));
          ref.onDispose(client.close);
          return client;
        }),
      ],
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await settle(tester);
  return world;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final done = find.textContaining('Harbour is copied');

  testWidgets('the end of a copy reaches the owner once', (tester) async {
    final world = await _pump(tester);
    expect(find.textContaining('Harbour'), findsNothing);
    world.import = {...world.import!, 'state': 'done'};
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(done, findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Warning')), findsNothing);
    await tester.tap(find.text('Next steps'));
    await settle(tester);
    expect(find.text('the page of the copy'), findsOneWidget);

    final again = await _pump(tester);
    again.import = {...world.import!};
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(find.text('shell'), findsOneWidget);
    expect(done, findsNothing);
  });

  testWidgets('nobody else asks for the copy', (tester) async {
    final world = await _pump(tester, owner: false);
    expect(world.reads, 0);
  });
}
