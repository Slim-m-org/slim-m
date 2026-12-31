// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The thin line above the channels: for the owner alone, there from the
/// moment a copy starts, and gone when it ends.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/features/move_server/widgets/move_server_line.dart';
import 'package:slimm_app/src/features/move_server/widgets/move_server_news_banner.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart';

final _anyLine = find.textContaining(RegExp('^(Copying from|Discord copy)'));

typedef _App = ({
  MoveWorld world,
  StreamController<ServerEvent> live,
  ProviderContainer container,
});

Future<_App> _open(
  WidgetTester tester, {
  bool owner = true,
  Map<String, dynamic>? import,
  Map<String, dynamic>? host,
}) async {
  final world = MoveWorld()
    ..import = import
    ..hostMove = host;
  final live = StreamController<ServerEvent>.broadcast(sync: true);
  addTearDown(live.close);
  final overrides = [
    liveEventsProvider.overrideWithValue(live.stream),
    roleLadderProvider.overrideWithValue(
      RoleLadder(permissions: 0, isOwner: owner),
    ),
    apiProvider.overrideWith((ref) {
      final client = testApi((request) async => world.answer(request));
      ref.onDispose(client.close);
      return client;
    }),
  ];
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const MoveServerNewsHost(
          child: Scaffold(
            body: Column(children: [MoveServerLine(), Text('channels')]),
          ),
        ),
      ),
      GoRoute(
        path: Routes.spaceSettings,
        builder: (_, _) => const Text('the page of the copy'),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await settle(tester);
  final container = ProviderScope.containerOf(
    tester.element(find.text('channels')),
    listen: false,
  );
  return (world: world, live: live, container: container);
}

Future<void> _becomes(
  WidgetTester tester,
  _App app,
  Map<String, dynamic>? import,
) async {
  app.world.import = import;
  app.live.add(const DiscordImportChanged());
  await settle(tester);
}

Map<String, dynamic> _at(int messages, {String phase = 'history'}) =>
    importJson('running', {
      'phase': phase,
      'progress': {...progressJson, 'messages': messages},
    });

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('an app that was open before Start follows the copy to its end', (
    tester,
  ) async {
    final app = await _open(tester);
    expect(_anyLine, findsNothing);
    expect(find.text('channels'), findsOneWidget);

    await _becomes(tester, app, _at(1200));
    expect(find.text('Copying from Discord, 29%'), findsOneWidget);
    await _becomes(tester, app, {..._at(1200), 'state': 'paused'});
    expect(find.text('Discord copy paused, 29%'), findsOneWidget);
    // The first steps are gone through again, which is no step back.
    await _becomes(tester, app, _at(1200, phase: 'people'));
    expect(find.text('Copying from Discord, 29%'), findsOneWidget);
    await _becomes(tester, app, {
      ...importJson('done'),
      'finished_at': DateTime.now().millisecondsSinceEpoch,
    });
    expect(_anyLine, findsNothing);
    expect(find.textContaining('Harbour is copied'), findsOneWidget);
  });

  testWidgets('it leads to the page of the copy', (tester) async {
    await _open(tester, import: _at(2000));
    await tester.tap(find.text('Copying from Discord, 45%'));
    await settle(tester);
    expect(find.text('the page of the copy'), findsOneWidget);
  });

  testWidgets('it says what the page of the copy says', (tester) async {
    final app = await _open(tester, import: _at(0));
    expect(find.text('Copying from Discord, 5%'), findsOneWidget);
    final reads = app.world.reads;
    final seen = DiscordImportOverview.fromJson({
      'names_shown': true,
      'import': _at(4000),
    });
    app.container.read(latestImportOverviewProvider.notifier).see(seen);
    await settle(tester);
    expect(find.text('Copying from Discord, 85%'), findsOneWidget);
    expect(app.world.reads, reads);
  });

  testWidgets('with the host bot it shows the number of the host, never less', (
    tester,
  ) async {
    Map<String, dynamic> copy(int messages) => {
      ..._at(messages),
      'bot_of_host': true,
    };
    final app = await _open(
      tester,
      import: copy(1200),
      host: hostJson('copying', {'percent': 17}),
    );
    expect(find.text('Copying from Discord, 17%'), findsOneWidget);
    for (final (percent, shown) in [(31, 31), (null, 31), (12, 31), (40, 40)]) {
      app.world.hostMove = hostJson('copying', {'percent': percent});
      await _becomes(tester, app, copy(3000));
      expect(find.text('Copying from Discord, $shown%'), findsOneWidget);
    }
    app.world.hostMove = null;
    await _becomes(tester, app, copy(4000));
    expect(find.text('Copying from Discord, 40%'), findsOneWidget);
    app.world.hostMove = hostJson('copying', {'trouble': 'bot_gone'});
    await _becomes(tester, app, copy(4000));
    expect(find.text('Copy needs you, 40%'), findsOneWidget);
  });

  testWidgets('one that was stopped on the page of the host is told of', (
    tester,
  ) async {
    final copy = {..._at(1200), 'bot_of_host': true};
    final app = await _open(tester, import: copy);
    app.world.hostMove = hostJson('stopped', {'trouble': 'owner_changed'});
    await _becomes(tester, app, {
      ...copy,
      'state': 'cancelled',
      'finished_at': DateTime.now().millisecondsSinceEpoch,
    });
    expect(_anyLine, findsNothing);
    expect(find.textContaining('has a new owner on Discord'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a copy from Slack names Slack', (tester) async {
    await _open(tester, import: slackJson('running'));
    expect(find.textContaining('Copying from Slack, '), findsOneWidget);
  });

  testWidgets('nobody else sees it or asks for it', (tester) async {
    final app = await _open(tester, owner: false, import: _at(1200));
    await _becomes(tester, app, _at(1300));
    expect(_anyLine, findsNothing);
    expect(app.world.reads, 0);
  });

  testWidgets('while nothing is copied nobody asks again and again', (
    tester,
  ) async {
    final app = await _open(tester);
    expect(app.world.reads, 1);
    await tester.pump(const Duration(minutes: 5));
    expect(app.world.reads, 1);
  });
}
