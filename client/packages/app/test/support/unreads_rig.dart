// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A real unreads screen over an in-memory store and a canned API, for its tests.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/screens/unreads_screen.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/modal_page.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import 'async_wait.dart';
import 'fake_api.dart';

const unreadsTokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

api.Message unreadsMessage(
  String id,
  String channelId,
  int seq,
  String content, {
  int? createdAt,
}) => api.Message(
  id: id,
  channelId: channelId,
  authorId: 'ada',
  authorDisplayName: 'Ada',
  seq: seq,
  content: content,
  createdAt: createdAt ?? seq * 1000,
  editedAt: null,
  mentionsMe: false,
);

class UnreadsRig {
  final db = SlimmDatabase(NativeDatabase.memory());
  late final store = MessageStore(db);
  final posted = <List<String>>[];
  Map<String, Object?>? voicePage;
  List<Map<String, Object?>> Function(int? before)? pageFor;
  int pageFetches = 0;
  bool failPages = false;
  final blockedIds = <String>[];
  late final ProviderContainer container;

  UnreadsRig() {
    SharedPreferences.setMockInitialValues({});
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          api.SessionStore(tokens: unreadsTokens),
        ),
        storeProvider.overrideWith((ref) async => store),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        mockApiOverride((request) async {
          if (request.url.path == '/blocks') {
            return http.Response(
              jsonEncode(blockedIds),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.endsWith('/messages')) pageFetches++;
          if (request.url.path.endsWith('/messages') && failPages) {
            return http.Response('{}', 500);
          }
          if (request.url.path == '/channels/dev/messages') {
            final before = int.tryParse(
              request.url.queryParameters['before'] ?? '',
            );
            return http.Response(
              jsonEncode(pageFor?.call(before) ?? [?voicePage]),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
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
    await store.applyMessage(unreadsMessage('m1', 'gen', 1, 'lunch at noon?'));
    await store.applyMessage(unreadsMessage('m2', 'dev', 1, 'ship it'));
    await store.applyMessage(unreadsMessage('m3', 'dev', 2, 'and then some'));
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

  /// The screen pushed as its route, so a stray tap can reach the real barrier.
  Future<GoRouter> openRouted(
    WidgetTester tester,
    Size window, {
    bool? touch,
  }) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    addTearDown(container.dispose);
    addTearDown(db.close);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(body: Text('home')),
        ),
        GoRoute(
          path: '/unreads',
          pageBuilder: (context, state) =>
              modalPage(context, const UnreadsScreen()),
        ),
        GoRoute(
          path: '/channels/:id/m/:mid',
          builder: (context, state) => Scaffold(
            body: Text(
              'message ${state.pathParameters['id']} ${state.pathParameters['mid']}',
            ),
          ),
        ),
        GoRoute(
          path: '/channels/:id',
          builder: (context, state) =>
              Scaffold(body: Text('channel ${state.pathParameters['id']}')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.light, AppTokens.light),
          routerConfig: router,
          builder: touch == null
              ? null
              : (context, child) =>
                    AppTouchTargets(enabled: touch, child: child!),
        ),
      ),
    );
    unawaited(router.push('/unreads'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await pumpFrames(tester);
    return router;
  }
}

Map<String, Object?> unreadsWire(
  String id,
  String author,
  int seq,
  String content,
) => {
  'id': id,
  'channel_id': 'dev',
  'author_id': author,
  'author_display_name': author,
  'seq': seq,
  'content': content,
  'created_at': seq * 1000,
  'mentions_me': false,
};

List<Map<String, Object?>> unreadsPage(
  List<Map<String, Object?>> wire,
  int? before,
) {
  final older = [
    for (final m in wire)
      if (before == null || (m['seq']! as int) < before) m,
  ]..sort((a, b) => (a['seq']! as int).compareTo(b['seq']! as int));
  return older.length <= 12 ? older : older.sublist(older.length - 12);
}
