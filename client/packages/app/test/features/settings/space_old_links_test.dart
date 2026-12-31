// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Links and names from before the short list still lead somewhere: every old
/// `/settings/...` path and pane id opens what it named, and search finds a
/// page by the name it used to have.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index_gates.dart';
import 'package:slimm_app/src/features/settings/providers/space_page_counts.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_section.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_pane.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_pane_names.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/source_gates.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/join_server.dart' show joinJson;
import '../channels/channel_management_harness.dart' show tokens;

/// Each path that was a screen, and the pane and page it opens now.
const _paths = <String, String>{
  'reports': 'reports',
  'joining': 'joining',
  'removed-members': 'removed-members',
  'last-online': 'members',
  'account-recovery': 'signing-in',
  'customize': 'customize',
  'move-server': 'import-export&page=import',
  'roles': 'roles',
  'permissions': 'channel-permissions',
  'emoji': 'emoji',
  'soundboard': 'soundboard',
  'space-voice': 'space-voice',
  'performance': 'retention',
  'storage': 'storage',
  'export': 'import-export',
  'analytics': 'analytics',
  'server-metrics': 'server-health',
  'debug-logs': 'server-health&page=logs',
  'dock': 'dock',
  'bots': 'bots',
  'webhooks': 'webhooks',
};

/// Each pane id the list before this one had, and what holds its rows now.
const _paneIds = <String, String>{
  'reports': 'reports',
  'removed-members': 'removed-members',
  'joining': 'joining',
  'invites': 'invites',
  'last-online': 'members',
  'account-recovery': 'signing-in',
  'customize': 'customize',
  'move-server': 'import-export',
  'roles': 'roles',
  'channel-permissions': 'channel-permissions',
  'emoji': 'emoji',
  'soundboard': 'soundboard',
  'space-voice': 'space-voice',
  'retention': 'retention',
  'performance': 'retention',
  'storage': 'storage',
  'export': 'import-export',
  'analytics': 'analytics',
  'audit-log': 'audit-log',
  'server-metrics': 'server-health',
  'debug-logs': 'server-health',
  'dock': 'dock',
  'bots': 'bots',
  'webhooks': 'webhooks',
};

/// What somebody types who knows the old list, or only what they want, and
/// where the first result stands.
const _searches = <String, String>{
  'customize': 'Name and look',
  'icon': 'Space picture',
  'soundboard': 'Soundboard',
  'retention and limits': 'Messages and files',
  'message retention': 'Keep messages',
  'photo metadata': 'Remove from photos',
  'voice and screen share': 'Calls',
  'addons': 'Modules and bots',
  'removed members': 'Removed',
  'last online': 'Members',
  'new invite': 'Invites',
  'active invites': 'Invites',
  'who can invite': 'Members can invite',
  'how to join': 'Joining',
  'new people': 'Approve new people',
  'removals': 'Removed',
  'reset codes': 'Password reset code',
  'account recovery': 'Signing in',
  'channel permissions': 'Channels',
  'moderation history': 'History',
  'server metrics': 'Server health',
  'debug logs': 'Server health',
  'background sweeps': 'Automatic clean-up',
  'export': 'Download a copy',
  'export this space': 'Download a copy',
  'reclaimable': 'On disk',
  'can be freed': 'On disk',
  'free up space': 'Retention and compression',
  'what uses it': 'Usage',
  'storage by channel': 'Usage',
  'attachment storage by member': 'Usage',
  'mute alerts': 'Notify me of alerts',
  'server alerts': 'Notify me of alerts',
  'resident memory': 'System',
  'websocket connections': 'System',
  'db pool': 'System',
  'request volume': 'Requests',
  'server memory use': 'Memory over time',
  'webhooks': 'Webhooks',
  'rules': 'Rules',
  'audit log': 'Audit log',
  'update': 'Modules',
  'version': 'Modules',
  'moderator': 'Roles',
  'cleanup': 'Automatic clean-up',
  'who can see': 'Channels',
  'read only': 'Channels',
  'notification': 'Notify me of alerts',
};

Future<({List<SettingsPaneGroup> groups, List<SettingsEntry> found})> _space(
  WidgetTester tester,
  int permissions, {
  bool isOwner = false,
}) async {
  late List<SettingsPaneGroup> groups;
  late List<SettingsEntry> rows;
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        myPermissionsProvider.overrideWithValue(permissions),
        roleLadderProvider.overrideWithValue(
          RoleLadder(permissions: permissions, isOwner: isOwner),
        ),
        hasImportProvider.overrideWithValue(false),
        listedChannelRightsProvider.overrideWith((ref) => const {}),
        openReportsCountProvider.overrideWithValue(null),
        joiningCountProvider.overrideWithValue(null),
        openAlertsCountProvider.overrideWithValue(null),
        moduleUpdatesCountProvider.overrideWithValue(null),
        spaceSearchEntriesProvider.overrideWith(
          (ref) => [
            for (final entry in spaceSettingsIndex)
              if (entry.gate == null ||
                  (entry.gate == SettingsGate.owner ? isOwner : true))
                entry,
          ],
        ),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          groups = spaceSettingsPaneGroups(ref);
          rows = ref.watch(spaceSearchEntriesProvider);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return (groups: groups, found: settingsSearchEntries(groups, rows));
}

/// What `/me` has said so far: nothing yet on a cold start.
final _rights = StateProvider<int>((ref) => 0);

/// Opens `/settings/invites` in the app's own router before any right is known.
Future<ProviderContainer> _coldInvites(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWith((ref) => ref.watch(_rights)),
      listedChannelRightsProvider.overrideWith((ref) => const {}),
      mockApiOverride(
        (request) async => switch (request.url.path) {
          '/invites' => joinJson(<Object>[]),
          '/version' => joinJson({
            'name': 'slim-m',
            'version': '1.0.0',
            'protocol': 1,
            'members_can_invite': true,
          }),
          _ => joinJson({'error': 'not found'}, 404),
        },
      ),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });
  final router = container.read(routerProvider)..go(Routes.myInvites);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await pumpFrames(tester, frames: 30);
  return container;
}

String _at(ProviderContainer container) =>
    container.read(routerProvider).state.uri.toString();

void main() {
  for (final size in const [Size(390, 844), Size(1280, 900)]) {
    for (final (name, right) in [
      ('a manager', Perm.manageServer),
      ('whoever may only invite', Perm.createInvite),
    ]) {
      testWidgets('a cold link to the invites leads $name to the tab, at '
          '${size.width}', (tester) async {
        final container = await _coldInvites(tester, size);
        expect(_at(container), Routes.myInvites);

        container.read(_rights.notifier).state = right;
        await pumpFrames(tester, frames: 30);

        expect(_at(container), Routes.spaceSettingsPane(SpacePane.invites));
        expect(find.text('No active invites'), findsOneWidget);
        expect(find.text('Joining and invites'), findsWidgets);
      });
    }
  }

  testWidgets('a member without Space settings keeps the list on its own', (
    tester,
  ) async {
    final container = await _coldInvites(tester, const Size(390, 844));
    container.read(_rights.notifier).state = Perm.viewChannel;
    await pumpFrames(tester, frames: 30);
    expect(_at(container), Routes.myInvites);
    expect(find.text('No active invites'), findsOneWidget);
    expect(find.byTooltip('Back to channels'), findsOneWidget);
  });

  for (final MapEntry(key: path, value: now) in _paths.entries) {
    testWidgets('/settings/$path leads to $now', (tester) async {
      final router = GoRouter(
        initialLocation: '/settings/$path',
        routes: [
          ...oldSpaceRoutes(),
          GoRoute(
            path: Routes.spaceSettings,
            builder: (_, _) => const SizedBox.shrink(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/settings/space?pane=$now',
      );
    });
  }

  testWidgets('every old pane id opens a page that is there', (tester) async {
    final space = await _space(tester, Perm.all, isOwner: true);
    final pages = [for (final g in space.groups) ...g.panes];
    for (final MapEntry(key: old, value: now) in _paneIds.entries) {
      final (pane, page) = resolveSpacePane(old, null);
      expect(pane, now, reason: old);
      final holder = pages.where((p) => p.holds(pane));
      expect(holder, hasLength(1), reason: old);
      if (page != null) {
        expect(
          holder.single.content(pane).subPages,
          contains(page),
          reason: old,
        );
      }
    }
  });

  testWidgets('search finds pages and settings by their old names', (
    tester,
  ) async {
    final space = await _space(tester, Perm.all, isOwner: true);
    for (final MapEntry(key: typed, value: label) in _searches.entries) {
      expect(
        searchSettings(typed, space.found).map((e) => e.label),
        contains(label),
        reason: typed,
      );
    }
  });

  testWidgets('a right inside a role says that it is in each role', (
    tester,
  ) async {
    final space = await _space(tester, Perm.all, isOwner: true);
    final rights = [
      for (final e in space.found)
        if (e.pane == SpacePane.roles &&
            !const {'Roles', 'Roles and permissions'}.contains(e.label))
          e,
    ];
    expect(rights.map((e) => e.label), contains('Send messages'));
    expect(
      {for (final e in rights) e.place},
      {'In each role'},
      reason: 'on a phone the result opens the list of roles, not the right',
    );
  });

  test('a page of Space settings that the server names is there', () async {
    final named = RegExp(r'Space settings, ([A-Z][a-z ]+?)[.)]');
    final sources = Directory('../../../crates/slimm-server/src')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.rs'));
    final found = {
      for (final file in sources)
        for (final match in named.allMatches(
          stripComments(file.readAsStringSync()),
        ))
          match[1]!,
    };
    expect(found, {'Joining and invites', 'Server health'});
  });

  testWidgets('every page and tab is found by its name', (tester) async {
    final space = await _space(tester, Perm.all, isOwner: true);
    for (final page in space.groups.expand((g) => g.panes)) {
      for (final pane in [page, ...page.tabs]) {
        final hits = searchSettings(
          pane.label,
          space.found,
        ).where((e) => e.label == pane.label);
        expect(hits, isNotEmpty, reason: pane.label);
        expect(page.holds(hits.first.pane), isTrue, reason: pane.label);
      }
    }
  });

  testWidgets('search says where a tab is, and offers no page that is closed', (
    tester,
  ) async {
    final all = await _space(tester, Perm.all, isOwner: true);
    final removed = all.found.firstWhere((e) => e.label == 'Removed');
    expect(removed.place, 'Members');
    expect(settingsPlaces(all.groups)['removed-members'], 'Members > Removed');
    expect(settingsPlaces(all.groups)['storage'], 'Storage');

    final banner = await _space(tester, Perm.banMembers);
    expect({for (final e in banner.found) e.pane}, {'removed-members'});
    expect(
      searchSettings('removed members', banner.found).map((e) => e.label),
      contains('Members'),
      reason: 'the only tab is not named on screen, so the page answers for it',
    );
  });

  test('a page link opens the pane first and the page on top', () {
    expect(
      Routes.spaceSettingsPane(SpacePane.health, page: SpaceSubPage.logs),
      '/settings/space?pane=server-health&page=logs',
    );
  });
}
