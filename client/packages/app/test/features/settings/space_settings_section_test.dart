// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space settings screen: its three groups beside the open page, what a
/// person with one right finds on it, and a reason for who has none. Who sees
/// which page is `space_settings_pages_test.dart`.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_notice.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes_chrome.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_app/src/action_labels.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// Answers the join-policy read with its map shape and every list endpoint
/// (reports, roles, invites, channels) with an empty list.
http.Response _respond(http.Request request) =>
    request.url.path.endsWith('/space/settings')
    ? http.Response(
        jsonEncode({'join_policy': 'invite'}),
        200,
        headers: {'content-type': 'application/json'},
      )
    : http.Response('[]', 200, headers: {'content-type': 'application/json'});

List<Override> _overrides(int permissions) => [
  keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
  sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
  myPermissionsProvider.overrideWithValue(permissions),
  myVisibleChannelsProvider.overrideWith((ref) async => const []),
  listedChannelRightsProvider.overrideWith((ref) => const {}),
  mockApiOverride((request) async => _respond(request)),
];

Future<void> _pump(
  WidgetTester tester, {
  required int permissions,
  double width = 1100,
  List<Override> extraOverrides = const [],
}) async {
  tester.view.physicalSize = Size(width, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [..._overrides(permissions), ...extraOverrides],
  );
  addTearDown(container.dispose);
  final router = GoRouter(
    initialLocation: Routes.spaceSettings,
    routes: [
      GoRoute(
        path: Routes.spaceSettings,
        builder: (_, __) => const SpaceSettingsScreen(),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _heading(String page) => find.descendant(
  of: find.byWidgetPredicate((w) => w is SettingsPaneHeading),
  matching: find.text(page),
);

void main() {
  testWidgets('wide: three groups in order, the first page open beside them', (
    tester,
  ) async {
    await _pump(tester, permissions: Perm.all);

    final tops = [
      for (final text in ['SPACE', 'Calls', 'PEOPLE', 'Reports', 'SERVER'])
        tester.getTopLeft(find.text(text)).dy,
    ];
    expect(tops, [...tops]..sort());
    expect(_heading('Name and look'), findsOneWidget);
  });

  testWidgets('wide: another page takes its place, with its own button and '
      'tabs under its name', (tester) async {
    await _pump(tester, permissions: Perm.all);

    await tester.tap(find.text('Roles and permissions'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(_heading('Name and look'), findsNothing);
    final title = tester.getRect(_heading('Roles and permissions'));
    final tab = tester.getRect(find.text('Channels'));
    expect(tab.top, greaterThanOrEqualTo(title.bottom + AppSpacing.s8));
    expect(find.text(ActionLabels.createRole), findsWidgets);
  });

  testWidgets('compact: a page opens in place and back returns to the list', (
    tester,
  ) async {
    await _pump(tester, permissions: Perm.all, width: 500);

    expect(find.text('Name and look'), findsOneWidget);
    await tester.tap(find.text('Joining and invites'));
    await tester.pumpAndSettle();
    expect(find.text('Who can join'), findsOneWidget);
    expect(find.text('Calls'), findsNothing);

    await tester.tap(find.byTooltip('Back to space settings'));
    await tester.pumpAndSettle();
    expect(find.text('Calls'), findsOneWidget);
  });

  testWidgets('one tab is no tab: only the page name is shown', (tester) async {
    await _pump(tester, permissions: Perm.viewModerationHistory);

    expect(_heading('Reports'), findsOneWidget);
    expect(find.text('History'), findsNothing);
    expect(
      find.text('Open'),
      findsNothing,
      reason: 'GET /reports needs MANAGE_MESSAGES, so no open queue here',
    );
  });

  testWidgets('a group with no page has no heading', (tester) async {
    await _pump(tester, permissions: Perm.createInvite);

    expect(find.text('PEOPLE'), findsOneWidget);
    expect(find.text('SPACE'), findsNothing);
    expect(find.text('SERVER'), findsNothing);
  });

  testWidgets('a caller holding none of the gating bits gets a stated reason, '
      'not a blank page', (tester) async {
    await _pump(
      tester,
      permissions: 0,
      extraOverrides: [
        meProvider.overrideWith(
          (ref) async => const api.Me(
            id: 'self',
            username: 'self',
            displayName: 'Self',
            createdAt: 0,
            permissions: 0,
          ),
        ),
      ],
    );

    expect(find.byType(SettingsNotice), findsOneWidget);
    final body = tester.getRect(find.byWidgetPredicate((w) => w is Scaffold));
    final notice = tester.getRect(
      find.byWidgetPredicate((w) => w is SettingsNotice),
    );
    expect(
      notice.center.dy,
      closeTo(body.center.dy, 80),
      reason: 'the empty state is centred in its page, not pinned to the top',
    );
    expect(
      find.textContaining('None of your roles grant access'),
      findsOneWidget,
    );
    expect(
      find.textContaining('An administrator can grant you access'),
      findsOneWidget,
      reason:
          'a stated absence that does not say what would change it is only '
          'half the fix',
    );
  });

  testWidgets('a failed profile load shows an error, not a no-access notice', (
    tester,
  ) async {
    await _pump(
      tester,
      permissions: 0,
      extraOverrides: [
        meProvider.overrideWith((ref) async => throw StateError('offline')),
      ],
    );

    expect(find.byWidgetPredicate((w) => w is AppErrorState), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is SettingsNotice), findsNothing);
    expect(find.textContaining('None of your roles'), findsNothing);
  });

  testWidgets('the join-policy row opens its picker, from Joining', (
    tester,
  ) async {
    await _pump(tester, permissions: Perm.all);
    await tester.tap(find.text('Joining and invites'));
    await tester.pumpAndSettle();
    // Tapping the row opens the picker directly; there is no pane to enter.
    await tester.tap(find.text('Who can join'));
    await tester.pumpAndSettle();
    expect(find.text('Anyone with the address'), findsOneWidget);
  });
}
