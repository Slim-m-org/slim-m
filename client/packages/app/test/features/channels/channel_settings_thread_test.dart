// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A private thread's settings: only what a private thread has, its people
/// among it, and a lock that somebody else turns shows at once.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/channels/screens/channel_settings_screen.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart' show Channel;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../ui_snapshot_fonts.dart';

Channel _channel(String id, String name, {String? privateUnder}) => Channel(
  id: id,
  name: name,
  kind: 'text',
  createdAt: 0,
  position: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
  privateUnder: privateUnder,
);

final _thread = _channel('t1', 'ticket-7', privateUnder: 'c1');

api.UserProfile _member(String id, String name) => api.UserProfile(
  id: id,
  username: name.toLowerCase(),
  displayName: name,
  createdAt: 0,
);

/// What the server holds of the thread, and what it was asked.
class _Server {
  final requests = <String>[];
  final events = StreamController<api.ServerEvent>.broadcast();
  bool isLocked = false;
  bool isInvitable = true;
  bool refuses = false;
  final people = <String>['u1'];

  http.Response answer(http.Request request) {
    final path = request.url.path;
    requests.add('${request.method} $path');
    if (refuses && request.method != 'GET') {
      return _json({'error': 'not allowed'}, 403);
    }
    if (path.endsWith('/thread-lock')) {
      if (request.method == 'PUT') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        isLocked = body['locked'] as bool;
        isInvitable = body['invitable'] as bool? ?? isInvitable;
        return http.Response('', 204);
      }
      return _json({'locked': isLocked, 'invitable': isInvitable});
    }
    if (path.contains('/thread-members')) {
      final id = path.split('/').last;
      if (request.method == 'PUT') people.add(id);
      if (request.method == 'DELETE') people.remove(id);
      if (request.method != 'GET') return http.Response('', 204);
      return _json([
        for (final id in people) {'user_id': id, 'joined_at': 0},
      ]);
    }
    return _json(<Object>[]);
  }

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: const {'content-type': 'application/json'},
  );
}

Future<_Server> _pump(
  WidgetTester tester, {
  int permissions = Perm.manageChannels | Perm.manageRoles | Perm.manageServer,
  Size size = const Size(900, 1800),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final server = _Server();
  addTearDown(server.events.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'u9',
              accessToken: 'access',
              refreshToken: 'refresh',
              accessExpiresAt: 4102444800000,
            ),
          ),
        ),
        myPermissionsProvider.overrideWithValue(permissions),
        liveEventsProvider.overrideWithValue(server.events.stream),
        channelByIdProvider.overrideWith(
          (ref, String id) =>
              Stream.value(id == 'c1' ? _channel('c1', 'help') : null),
        ),
        membersProvider.overrideWith(
          (ref) async => [_member('u1', 'Ada'), _member('u2', 'Ben')],
        ),
        mockApiOverride((request) async => server.answer(request)),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: ChannelSettingsScreen(
          args: ChannelSettingsRouteArgs(channel: _thread, wasOpen: false),
        ),
      ),
    ),
  );
  await _settle(tester);
  return server;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

AppToggle _toggle(WidgetTester tester, String label) => tester
    .widgetList<AppToggle>(find.bySubtype<AppToggle>())
    .singleWhere((one) => one.semanticLabel == label);

void main() {
  test('a private thread says which channel it belongs to', () async {
    final container = ProviderContainer(
      overrides: [
        channelByIdProvider.overrideWith(
          (ref, String id) =>
              Stream.value(id == 'c1' ? _channel('c1', 'help') : _thread),
        ),
      ],
    );
    addTearDown(container.dispose);
    final said = container.listen(privateThreadOriginProvider('t1'), (_, _) {});
    final other = container.listen(
      privateThreadOriginProvider('c1'),
      (_, _) {},
    );
    await pumpEventQueue();
    expect(said.read(), 'A private thread in #help.');
    expect(other.read(), isNull);
  });

  testWidgets('it has nothing that a private thread does not have', (
    tester,
  ) async {
    final server = await _pump(tester);
    expect(find.text('Thread settings'), findsOneWidget);
    for (final text in [
      'Who can see this',
      'Private',
      'Topic',
      'retention',
      'Default notification',
      'Permissions',
      'Channel settings',
      'Could not load',
    ]) {
      expect(find.textContaining(text), findsNothing, reason: text);
    }
    expect(find.textContaining('It belongs to #help'), findsOneWidget);
    expect(find.text('Locked'), findsOneWidget);
    expect(find.text('Ada'), findsOneWidget);
    expect(
      server.requests.toSet().map((r) => r.split('/').last),
      containsAll(<String>['thread-lock', 'thread-members']),
    );
    expect(server.requests.where((r) => r.contains('retention')), isEmpty);
    expect(server.requests.where((r) => r.contains('overwrites')), isEmpty);
  });

  testWidgets('locking saves, and a lock from elsewhere shows at once', (
    tester,
  ) async {
    final server = await _pump(tester);
    _toggle(tester, 'Locked').onChanged!(true);
    await _settle(tester);
    expect(server.isLocked, isTrue);
    expect(server.isInvitable, isTrue, reason: 'the other one stays');
    expect(_toggle(tester, 'Locked').value, isTrue);

    server.isLocked = false;
    server.events.add(const api.OverwriteChanged(channelId: 't1'));
    await _settle(tester);
    expect(_toggle(tester, 'Locked').value, isFalse);
  });

  testWidgets('a refused lock goes back and says so', (tester) async {
    final server = await _pump(tester);
    server.refuses = true;
    _toggle(tester, 'Locked').onChanged!(true);
    await _settle(tester);
    expect(_toggle(tester, 'Locked').value, isFalse);
    expect(find.textContaining('change the thread'), findsOneWidget);
  });

  testWidgets('people are added and removed', (tester) async {
    final server = await _pump(tester);
    await tester.tap(find.text('Add someone...'));
    await _settle(tester);
    // Only who is not in it yet is offered; Ada stands on the page behind.
    expect(find.text('Ada'), findsOneWidget);
    await tester.tap(find.text('Ben'));
    await _settle(tester);
    expect(server.people, ['u1', 'u2']);
    expect(find.text('Ben'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Remove Ada from the thread'));
    await _settle(tester);
    expect(server.people, ['u2']);
    expect(find.text('Ada'), findsNothing);
  });

  testWidgets('who only manages roles has nothing to set here', (tester) async {
    final server = await _pump(tester, permissions: Perm.manageRoles);
    expect(find.textContaining('None of your roles'), findsOneWidget);
    expect(find.text('Locked'), findsNothing);
    expect(server.requests.where((r) => r.contains('thread')), isEmpty);
  });

  testWidgets('it fits a phone with text twice as large', (tester) async {
    // The test font is twice as wide as the app's own.
    await tester.runAsync(
      () => loadFontFamily(AppFonts.sans, const [
        '../design_system/fonts/IBMPlexSans-Regular.ttf',
        '../design_system/fonts/IBMPlexSans-SemiBold.ttf',
      ]),
    );
    await _pump(tester, size: const Size(390, 3000), scale: 2);
    expect(tester.takeException(), isNull);
  });
}
