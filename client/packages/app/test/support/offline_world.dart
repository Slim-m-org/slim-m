// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone or desktop that has stored data, and a server that hangs, crawls,
/// drops or is gone, for the offline tests.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show SlimMApp;
import 'package:slimm_app/src/features/accounts/providers/account_services.dart';
import 'package:slimm_app/src/features/members/providers/presence_activity_reporter.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../ui_snapshot_fixture_data.dart' show fixtureResponse;
import '../ui_snapshot_support.dart' show snapshotBoundary;

enum ServerMood { healthy, hang, slow, dropHalf, gone }

class OfflineServer {
  OfflineServer([this.mood = ServerMood.hang]);

  ServerMood mood;
  var requests = 0;
  final paths = <String>[];

  /// Answers beyond the shared fixture's, by path.
  final extra = <String, http.Response Function(http.Request)>{};

  Future<http.Response> answer(http.Request request) async {
    requests++;
    paths.add('${request.method} ${request.url.path}');
    switch (mood) {
      case ServerMood.hang:
        return Completer<http.Response>().future;
      case ServerMood.gone:
        throw http.ClientException('Connection refused', request.url);
      case ServerMood.dropHalf:
        if (requests.isEven) {
          throw http.ClientException('Connection reset', request.url);
        }
      case ServerMood.slow:
        await Future<void>.delayed(const Duration(seconds: 8));
      case ServerMood.healthy:
        break;
    }
    if (request.url.path == '/auth/refresh') {
      return _json({
        'user_id': selfId,
        'access_token': 'b',
        'refresh_token': 's',
        'access_expires_at': 99999999999999,
      });
    }
    if (request.url.path == '/channels' && request.method == 'GET') {
      return _json([
        for (final c in storedChannels)
          {
            'id': c.id,
            'name': c.name,
            'kind': c.kind,
            'created_at': 0,
            if (c.dmParticipantId case final other?) 'dm_participant_id': other,
          },
      ]);
    }
    if (request.url.path == '/sync') return _json({'scopes': <Object>[]});
    final own = extra[request.url.path];
    return own != null ? own(request) : fixtureResponse(request);
  }
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: const {'content-type': 'application/json'},
);

const selfId = 'user-nick';

Map<String, Object?> storedMessage(
  String id,
  String channelId,
  int seq,
  String content, {
  String author = 'user-ada',
}) => {
  'id': id,
  'channel_id': channelId,
  'author_id': author,
  'author_display_name': author == selfId ? 'Nick' : 'Ada Lovelace',
  'seq': seq,
  'content': content,
  'created_at': 1760000000000 + seq * 60000,
  'edited_at': null,
};

const storedChannels = [
  api.Channel(id: 'c-general', name: 'general', kind: 'text', createdAt: 0),
  api.Channel(id: 'c-random', name: 'random', kind: 'text', createdAt: 0),
  api.Channel(
    id: 'd-ada',
    name: 'Ada Lovelace',
    kind: 'dm',
    createdAt: 0,
    dmParticipantId: 'user-ada',
  ),
];

class OfflineApp {
  OfflineApp(this.server, {this.stored = true, this.signedIn = true});

  final OfflineServer server;
  final bool stored;
  final bool signedIn;
  late ProviderContainer container;
  late SlimmDatabase db;

  Future<void> boot(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    bool lapsed = true,
  }) async {
    SharedPreferences.setMockInitialValues(const {});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = SlimmDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        databaseProvider.overrideWith((ref) => db),
        // The real one polls the host's idle time on a timer of its own.
        systemIdleProvider.overrideWithValue(null),
        apiHttpClientProvider.overrideWithValue(
          () => MockClient(server.answer),
        ),
      ],
    );
    if (signedIn) {
      container
          .read(sessionProvider)
          .set(
            api.TokenPair(
              userId: selfId,
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: lapsed ? 1 : 99999999999999,
            ),
          );
    }
    if (stored) {
      final store = await container.read(storeProvider.future);
      await store.upsertChannels(storedChannels);
      await store.applyMessages([
        for (final m in [
          storedMessage('m1', 'c-general', 1, 'stored hello from before'),
          storedMessage('m2', 'c-general', 2, 'and a second stored line'),
          storedMessage('m3', 'd-ada', 1, 'a stored direct message'),
        ])
          api.Message.fromJson(m),
      ]);
    }
    startAccountServices(container);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: snapshotBoundary,
          child: SlimMApp(isDesktopOverride: size.width > 700),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  void go(String location) => container.read(routerProvider).go(location);

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(minutes: 11));
    await db.close();
  }
}

/// Every string on screen, once each, in paint order.
List<String> shownTexts(WidgetTester tester) => {
  for (final element in find.byWidgetPredicate((w) => w is RichText).evaluate())
    (element.widget as RichText).text.toPlainText().trim(),
}.where((t) => t.length > 1).toList();
