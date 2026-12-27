// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The news of a copy above the shell: for the owner alone, until it was seen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/features/move_server/widgets/move_server_news_banner.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart';

Map<String, dynamic> _running() => importJson('running', {
  'finished_at': DateTime.now().millisecondsSinceEpoch,
});

Future<MoveWorld> _pump(
  WidgetTester tester, {
  bool owner = true,
  bool hasImport = true,
  String state = 'running',
}) async {
  final world = MoveWorld();
  if (hasImport) world.import = {..._running(), 'state': state};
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

  testWidgets('one failed request keeps the way to the copy', (tester) async {
    final world = await _pump(tester);
    final shell = tester.element(find.text('shell'));
    final container = ProviderScope.containerOf(shell, listen: false);
    expect(container.read(hasImportProvider), isTrue);
    final reads = world.reads;
    world.readFault = 500;
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(world.reads, greaterThan(reads));
    expect(container.read(hasImportProvider), isTrue);
  });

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

    await _pump(tester, state: 'done');
    expect(find.text('shell'), findsOneWidget);
    expect(done, findsNothing);
  });

  testWidgets('nobody else asks for the copy', (tester) async {
    final world = await _pump(tester, owner: false);
    expect(world.reads, 0);
  });

  testWidgets('a copy started since the app opened is told of as well', (
    tester,
  ) async {
    final world = await _pump(tester, hasImport: false);
    world.onWrite = (_) => world.import = _running();
    final container = ProviderScope.containerOf(
      tester.element(find.text('shell')),
    );
    await container
        .read(moveServerActionsProvider)
        .start(const DiscordImportOptions());
    await settle(tester);
    world.import = {...world.import!, 'state': 'done'};
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(done, findsOneWidget);
  });

  testWidgets('one failed answer does not end the asking', (tester) async {
    final world = await _pump(tester);
    world.readFault = 502;
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    world.import = {...world.import!, 'state': 'done'};
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(done, findsOneWidget);
  });

  testWidgets('a second pause for the same reason is news again', (
    tester,
  ) async {
    final paused = find.textContaining('has paused');
    final world = await _pump(tester);
    Future<void> becomes(Map<String, dynamic> now) async {
      world.import = {..._running(), ...now};
      final container = ProviderScope.containerOf(
        tester.element(find.text('shell')),
      );
      container.invalidate(latestImportOverviewProvider);
      await settle(tester);
    }

    const away = {
      'state': 'paused',
      'problem': 'away',
      'problem_code': 'discord_away',
    };
    await becomes(away);
    expect(paused, findsOneWidget);
    await tester.tap(find.text('Dismiss'));
    await settle(tester);
    expect(paused, findsNothing);
    await becomes(const {});
    await becomes(away);
    expect(paused, findsOneWidget);
  });

  test('one that ended before it began does not claim a copy', () {
    final news = newsOf(
      DiscordImport.fromJson(
        importJson('failed', {'phase': 'agreement', 'problem': 'ended'}),
      ),
      now: DateTime.now(),
    );
    expect(news?.words, 'The copy of Harbour ended before it began.');
  });

  test('an export that could not be read says so', () {
    final news = newsOf(
      DiscordImport.fromJson(
        slackJson('failed', more: {'phase': 'agreement', 'problem': 'bad'}),
      ),
      now: DateTime.now(),
    );
    expect(news?.words, 'The export could not be read.');
  });
}
