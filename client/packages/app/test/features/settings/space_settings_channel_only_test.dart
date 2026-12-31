// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member who may manage roles in one channel only, by an overwrite: Channel
/// permissions is a pane they may open, so every way in must lead to it, and
/// only when the server also shows them the role list its grid is built from.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/channels/screens/channel_settings_screen.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_channel_rows.dart';
import 'package:slimm_app/src/features/channels/widgets/space_menu_button.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'member',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _channel = api.Channel(
  id: 'c1',
  kind: 'text',
  name: 'project',
  createdAt: 0,
  permissions: Perm.viewChannel | Perm.manageRoles,
);

const _row = data.Channel(
  id: 'c1',
  name: 'project',
  kind: 'text',
  createdAt: 0,
  position: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
);

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Answers as the server does for this member. [keepsRoles] is a server from
/// before `GET /roles` let a channel's own role manager through.
Future<http.Response> _server(
  http.Request request, {
  required bool keepsRoles,
}) async {
  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
  return switch (request.url.path) {
    '/me' => json({
      'id': 'me',
      'username': 'me',
      'display_name': 'Me',
      'created_at': 0,
      'permissions': Perm.viewChannel,
    }),
    '/roles' when keepsRoles => json({'error': 'forbidden'}, 403),
    '/roles' => json([
      {
        'id': 'everyone',
        'name': '@everyone',
        'permissions': 0,
        'is_everyone': true,
        'created_at': 0,
        'position': 0,
        'member_count': 0,
      },
    ]),
    '/channels/c1/overwrites' => json({
      'overwrites': <Object>[],
      'synced': false,
    }),
    '/members' || '/channels/c1/members' => json(<Object>[]),
    '/space/settings' => json(<String, Object>{}),
    '/version' => json({
      'name': 'slimm',
      'version': '1.0.0',
      'protocol': 1,
      'members_can_invite': true,
    }),
    _ => json({'error': 'not found'}, 404),
  };
}

Future<void> _pump(
  WidgetTester tester,
  Widget home, {
  bool keepsRoles = false,
  Stream<api.ServerEvent>? events,
  List<String>? asked,
}) async {
  tester.view.physicalSize = const Size(1100, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      myPermissionsProvider.overrideWithValue(Perm.viewChannel),
      listedChannelRightsProvider.overrideWith(
        (ref) => {_channel.id: _channel.permissions!},
      ),
      liveEventsProvider.overrideWithValue(events ?? const Stream.empty()),
      channelPermissionsProvider.overrideWith(
        (ref, id) async => _channel.permissions!,
      ),
      mockApiOverride((request) {
        asked?.add(request.url.path);
        return _server(request, keepsRoles: keepsRoles);
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: GoRouter(
          initialLocation: Routes.spaceSettings,
          routes: [
            GoRoute(path: Routes.spaceSettings, builder: (_, _) => home),
          ],
        ),
      ),
    ),
  );
  await _frames(tester);
}

const _menu = Scaffold(body: Center(child: SpaceMenuButton()));

final _channelRow = Scaffold(
  body: ManagedChannelRow(
    canManage: false,
    reorderable: false,
    channel: _row,
    row: (kebab) => const SizedBox(width: 300, height: 40, child: Text('row')),
  ),
);

const _settingsPane = Scaffold(
  body: SingleChildScrollView(
    child: ChannelSettingsPane(channel: _row, wasOpen: false),
  ),
);

Future<void> _openSpaceMenu(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel(RegExp('Space menu')).first);
  await _frames(tester);
}

Future<void> _openRowMenu(WidgetTester tester) async {
  await tester.tap(find.text('row'), buttons: kSecondaryButton);
  await _frames(tester);
}

void main() {
  testWidgets('Space settings opens on the list of channels', (tester) async {
    await _pump(tester, const SpaceSettingsScreen());
    expect(find.text('Roles and permissions'), findsWidgets);
    expect(find.text('Channels'), findsNothing, reason: 'the only tab');
  });

  testWidgets('the channel settings pane opens a working grid', (tester) async {
    await _pump(tester, _settingsPane);
    expect(find.textContaining('None of your roles'), findsNothing);
    expect(find.text('Could not load roles.'), findsNothing);
    expect(find.text('@everyone'), findsWidgets);
  });

  testWidgets('the channel row menu offers Channel settings', (tester) async {
    await _pump(tester, _channelRow);
    await _openRowMenu(tester);
    expect(find.text('Channel settings'), findsOneWidget);
    expect(find.text('Delete channel...'), findsNothing);
  });

  testWidgets('the Space menu offers Space settings, and keeps My invites', (
    tester,
  ) async {
    await _pump(tester, _menu);
    await _openSpaceMenu(tester);
    expect(find.text('Space settings'), findsOneWidget);
    expect(find.text('My invites'), findsOneWidget);
  });

  testWidgets('the Space menu has every entry from its first frame', (
    tester,
  ) async {
    await _pump(tester, _menu);
    await tester.tap(find.bySemanticsLabel(RegExp('Space menu')).first);
    await tester.pump();
    expect(find.text('Space settings'), findsOneWidget);
    expect(find.text('My invites'), findsOneWidget);
  });

  testWidgets('menu and rows ask for no channel list of their own', (
    tester,
  ) async {
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final asked = <String>[];
    await _pump(
      tester,
      Scaffold(
        body: Column(
          children: [
            const SpaceMenuButton(),
            ManagedChannelRow(
              canManage: false,
              reorderable: false,
              channel: _row,
              row: (kebab) => const Text('row'),
            ),
          ],
        ),
      ),
      events: events.stream,
      asked: asked,
    );
    ProviderScope.containerOf(
      tester.element(find.bySemanticsLabel(RegExp('Space menu')).first),
    ).listen(roleChangeWatcherProvider, (_, _) {});
    events
      ..add(const api.RoleChanged(roleId: 'everyone'))
      ..add(const api.OverwriteChanged(channelId: 'c1'));
    await _frames(tester);
    expect(asked, contains('/roles'));
    expect(asked.where((path) => path == '/channels'), isEmpty);
  });

  group('a server that keeps the role list opens no way in', () {
    testWidgets('screen', (tester) async {
      await _pump(tester, const SpaceSettingsScreen(), keepsRoles: true);
      expect(find.textContaining('None of your roles'), findsOneWidget);
    });

    testWidgets('Space menu', (tester) async {
      await _pump(tester, _menu, keepsRoles: true);
      await _openSpaceMenu(tester);
      expect(find.text('Space settings'), findsNothing);
      expect(find.text('My invites'), findsOneWidget);
    });

    testWidgets('channel row', (tester) async {
      await _pump(tester, _channelRow, keepsRoles: true);
      await _openRowMenu(tester);
      expect(find.text('Channel settings'), findsNothing);
    });

    testWidgets('channel settings pane', (tester) async {
      await _pump(tester, _settingsPane, keepsRoles: true);
      expect(find.textContaining('None of your roles'), findsOneWidget);
    });
  });
}
