// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where "Import a server" is offered: to a new Space by its setup and owner
/// list, and in Space settings only once an import exists.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_setup/widgets/owner_checklist.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../admin_setup/admin_setup_harness.dart';
import 'move_server_harness.dart';

const _name = 'Import a server';
const _result = ValueKey('settings-result-move-server-$_name');
const _sentence = 'Import a server when a Space is new.';

final _owner = roleLadderProvider.overrideWithValue(
  RoleLadder(permissions: Perm.all, isOwner: true),
);

final _moveRoute = GoRoute(
  path: Routes.adminMoveServer,
  builder: (_, _) => const Scaffold(body: Text('import-page')),
);

Future<MoveWorld> _pumpSettings(
  WidgetTester tester,
  void Function(MoveWorld world) arrange, {
  int others = 0,
}) async {
  tester.view.physicalSize = const Size(1100, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final world = MoveWorld();
  arrange(world);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        _owner,
        myPermissionsProvider.overrideWithValue(Perm.all),
        myVisibleChannelsProvider.overrideWith((ref) async => const []),
        membersProvider.overrideWith(
          (ref) async => members.take(others + 1).toList(),
        ),
        apiProvider.overrideWith((ref) {
          final client = testApi((request) async => world.answer(request));
          ref.onDispose(client.close);
          return client;
        }),
      ],
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: GoRouter(
          initialLocation: Routes.spaceSettings,
          routes: [
            GoRoute(
              path: Routes.spaceSettings,
              builder: (_, _) => const SpaceSettingsScreen(),
            ),
            _moveRoute,
          ],
        ),
      ),
    ),
  );
  await settle(tester);
  return world;
}

Future<void> _search(WidgetTester tester, String words) async {
  await tester.enterText(find.byKey(const Key('settings-search')), words);
  await settle(tester);
}

api.DiscordImportOverview _overview({
  String? state,
  bool copied = false,
  Map<String, dynamic>? removal,
}) => api.DiscordImportOverview.fromJson({
  'names_shown': true,
  'import': state == null ? null : importJson(state),
  'copied': copied ? copiedJson() : null,
  'removal': removal,
});

Future<void> _pumpList(WidgetTester tester, {int others = 0}) => pumpAdminSetup(
  tester,
  open: false,
  shell: const OwnerChecklist(),
  setup: SetupFacts(others: others),
  overrides: [_owner],
  routes: [_moveRoute],
);

void main() {
  test('an import exists while there is something to see to', () {
    for (final state in ['waiting', 'ready', 'running', 'paused', 'done']) {
      expect(hasImport(_overview(state: state)), isTrue, reason: state);
    }
    for (final state in [null, 'failed', 'cancelled']) {
      expect(hasImport(_overview(state: state)), isFalse, reason: '$state');
    }
    expect(hasImport(_overview(state: 'failed', copied: true)), isTrue);
    expect(hasImport(_overview(state: 'done', removal: removalJson())), isTrue);
    expect(
      hasImport(_overview(state: 'done', removal: removalJson(finishedAt: 2))),
      isFalse,
    );
  });

  testWidgets('a Space without an import has no row', (tester) async {
    await _pumpSettings(tester, (_) {});
    expect(find.text('Customize'), findsOneWidget);
    expect(find.text(_name), findsNothing);
  });

  testWidgets('a server that does not answer leaves the row out', (
    tester,
  ) async {
    await _pumpSettings(tester, (world) => world.readFault = 500);
    expect(find.text(_name), findsNothing);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('a Space with an import has the row', (tester) async {
    await _pumpSettings(
      tester,
      (world) => world
        ..import = importJson('done')
        ..copied = copiedJson(),
    );
    expect(find.text(_name), findsOneWidget);
  });

  for (final words in ['import', 'discord', 'slack', 'move']) {
    testWidgets('a new Space finds it by searching "$words"', (tester) async {
      await _pumpSettings(tester, (_) {});
      await _search(tester, words);
      await tester.tap(find.byKey(_result));
      await settle(tester);
      expect(find.text('Your Discord bot'), findsOneWidget);
      expect(find.text(_name), findsOneWidget, reason: 'the heading, no row');
    });

    testWidgets('a Space in use finds nothing for "$words"', (tester) async {
      await _pumpSettings(tester, others: 1, (_) {});
      await _search(tester, words);
      expect(find.byKey(_result), findsNothing);
    });
  }

  testWidgets('with an import, search finds it', (tester) async {
    await _pumpSettings(
      tester,
      (world) => world
        ..import = importJson('done')
        ..copied = copiedJson(),
    );
    await _search(tester, 'import');
    await tester.tap(find.byKey(_result));
    await settle(tester);
    expect(find.text('Copy again'), findsOneWidget);
  });

  testWidgets('a removal that ends keeps the page and drops the row', (
    tester,
  ) async {
    final world = await _pumpSettings(tester, (world) {
      world
        ..import = importJson('done')
        ..copied = copiedJson()
        ..removal = removalJson();
    });
    await tester.tap(find.text(_name));
    await settle(tester);
    world
      ..copied = null
      ..removal = removalJson(finishedAt: 5);
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(find.text(_name), findsOneWidget, reason: 'the heading, no row');
    expect(find.text('Your Discord bot'), findsNothing);
    expect(find.text('Copy again'), findsOneWidget);
  });

  testWidgets('a new Space gets the steps on the page', (tester) async {
    await pumpMoveServer(tester, (_) {});
    expect(find.text('Your Discord bot'), findsOneWidget);
    expect(find.text(_sentence), findsNothing);
  });

  testWidgets('a Space in use gets one sentence instead', (tester) async {
    await pumpMoveServer(tester, spaceIsNew: false, (_) {});
    expect(find.text('Your Discord bot'), findsNothing);
    expect(find.text(_sentence), findsOneWidget);
  });

  testWidgets('a Space in use that has an import keeps copying again', (
    tester,
  ) async {
    await pumpMoveServer(tester, spaceIsNew: false, (world) {
      world
        ..import = importJson('done')
        ..copied = copiedJson();
    });
    expect(find.text('Copy again'), findsOneWidget);
  });

  Future<void> pumpProfileStep(WidgetTester tester, {int others = 0}) async {
    await pumpAdminSetup(
      tester,
      setup: SetupFacts(others: others, capabilities: [api.discordClaimCodes]),
      overrides: [_owner],
      routes: [_moveRoute],
    );
    await tester.tap(find.text('Continue'));
    await settleSetup(tester);
  }

  testWidgets('the setup goes straight there', (tester) async {
    await pumpProfileStep(tester);
    expect(find.text('Coming from Discord or Slack?'), findsOneWidget);
    await tester.tap(find.text(_name));
    await settleSetup(tester);
    expect(find.text('import-page'), findsOneWidget);
  });

  testWidgets('the setup of a Space in use does not offer it', (tester) async {
    await pumpProfileStep(tester, others: 1);
    expect(find.text('Name your Space'), findsOneWidget);
    expect(find.text('Coming from Discord or Slack?'), findsNothing);
  });

  testWidgets('a new owner\'s list opens it', (tester) async {
    await _pumpList(tester);
    await tester.tap(find.text(_name));
    await settleSetup(tester);
    expect(find.text('import-page'), findsOneWidget);
  });

  testWidgets('the list drops it once somebody else has joined', (
    tester,
  ) async {
    await _pumpList(tester, others: 1);
    expect(find.text('Invite friends'), findsOneWidget);
    expect(find.text(_name), findsNothing);
  });
}
