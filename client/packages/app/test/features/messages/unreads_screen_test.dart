// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unreads: each unread channel with its new messages inline, done one by one
/// or all at once, without leaving the view.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_notification_overrides_controller.dart';
import 'package:slimm_app/src/features/messages/screens/unreads_screen.dart';
import 'package:slimm_app/src/features/messages/widgets/unread_section.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

api.Message _message(String id, String channelId, int seq, String content) =>
    api.Message(
      id: id,
      channelId: channelId,
      authorId: 'ada',
      authorDisplayName: 'Ada',
      seq: seq,
      content: content,
      createdAt: seq * 1000,
      editedAt: null,
      mentionsMe: false,
    );

class _Rig {
  final db = SlimmDatabase(NativeDatabase.memory());
  late final store = MessageStore(db);
  final posted = <List<String>>[];
  late final ProviderContainer container;

  _Rig() {
    SharedPreferences.setMockInitialValues({});
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        storeProvider.overrideWith((ref) async => store),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        mockApiOverride((request) async {
          if (request.url.path != '/read-states/read') {
            return http.Response('{}', 404);
          }
          final ids = (jsonDecode(request.body)['channel_ids'] as List)
              .cast<String>();
          posted.add(ids);
          return http.Response(
            jsonEncode([
              for (final id in ids)
                {
                  'channel_id': id,
                  'last_read_seq': 99,
                  'unread': 0,
                  'manually_unread': false,
                },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
  }

  Future<void> seed() async {
    await store.upsertChannels(const [
      api.Channel(id: 'gen', name: 'general', kind: 'text', createdAt: 1),
      api.Channel(id: 'dev', name: 'dev', kind: 'text', createdAt: 2),
    ]);
    await store.applyMessage(_message('m1', 'gen', 1, 'lunch at noon?'));
    await store.applyMessage(_message('m2', 'dev', 1, 'ship it'));
    await store.applyMessage(_message('m3', 'dev', 2, 'and then some'));
  }

  Future<void> open(WidgetTester tester) async {
    addTearDown(container.dispose);
    addTearDown(db.close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const UnreadsScreen(),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await pumpFrames(tester);
  }
}

void main() {
  testWidgets('shows every unread channel with its new messages inline', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    expect(find.text('lunch at noon?'), findsOneWidget);
    expect(find.text('ship it'), findsOneWidget);
    expect(find.text('and then some'), findsOneWidget);
  });

  testWidgets('marking one channel read leaves the others to read', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    await tester.tap(find.byKey(unreadSectionDoneKey('dev')));
    await waitUntil(tester, () => rig.posted.isNotEmpty);
    await pumpFrames(tester);

    expect(rig.posted.single, ['dev']);
    expect(find.text('ship it'), findsNothing);
    expect(find.text('lunch at noon?'), findsOneWidget);
  });

  testWidgets('mark all read finishes with nothing unread', (tester) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    await tester.tap(find.byKey(unreadsMarkAllKey));
    await waitUntil(tester, () => rig.posted.isNotEmpty);
    await pumpFrames(tester);

    expect(rig.posted.single, unorderedEquals(['gen', 'dev']));
    expect(find.text('You are all caught up.'), findsOneWidget);
  });

  testWidgets('shift+N marks the first channel done and steps to the next', (
    tester,
  ) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    await rig.open(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await waitUntil(tester, () => rig.posted.isNotEmpty);
    await pumpFrames(tester);

    expect(rig.posted.single, hasLength(1));
    expect(
      find.byKey(unreadSectionDoneKey(rig.posted.single.single)),
      findsNothing,
    );
    expect(find.text('Mark read'), findsOneWidget);
  });

  testWidgets('a muted channel is left out', (tester) async {
    final rig = _Rig();
    await tester.runAsync(rig.seed);
    rig.container
        .read(channelNotificationOverridesProvider.notifier)
        .state = const ChannelNotificationOverridesState(
      byChannel: {'gen': api.NotificationPreference.nothing},
      settled: true,
    );
    await rig.open(tester);

    expect(find.text('lunch at noon?'), findsNothing);
    expect(find.text('ship it'), findsOneWidget);
  });
}
