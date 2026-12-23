// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One message this build cannot read must not fail the whole catch-up: the
/// rest of the page is kept and the cursor still moves past the bad one.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart' hide Message, Channel;
import 'package:slimm_platform/testing.dart';

import '../support/quick_reconnect.dart';
import '../support/sync_harness.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Map<String, Object?> _message(String id, int seq) => {
  'id': id,
  'channel_id': 'c1',
  'author_id': 'alice',
  'author_display_name': 'Alice',
  'seq': seq,
  'content': 'hello $id',
  'created_at': 0,
  'edited_at': null,
};

void main() {
  testWidgets('an unreadable last message neither fails nor stalls catch-up', (
    tester,
  ) async {
    final asked = <int>[];
    final db = SlimmDatabase(NativeDatabase.memory());
    final store = MessageStore(db);
    await store.upsertChannels([
      const Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    ]);
    final server = (await tester.runAsync(SyncTestServer.start))!;
    await tester.pump();
    final router = RestRouter()
      ..on(
        'GET',
        '/channels',
        (_) => jsonResponse([
          {'id': 'c1', 'name': 'general', 'kind': 'text', 'created_at': 0},
        ]),
      )
      ..on('POST', '/sync', (request) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final cursor = (body['scopes'] as List).single as Map<String, dynamic>;
        final after = cursor['after_seq'] as int;
        asked.add(after);
        final stuck = after < 2;
        return jsonResponse({
          'scopes': [
            {
              'channel_id': 'c1',
              'messages': [
                if (stuck) _message('m1', 1),
                if (stuck) {'id': 'broken', 'seq': 2, 'channel_id': 'c1'},
              ],
              'has_more': stuck,
              'reset': false,
            },
          ],
        });
      })
      ..on(
        'POST',
        '/auth/ws-ticket',
        (_) => jsonResponse({'ticket': 'tix', 'expires_at': 0}),
      );
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(SessionStore()),
        storeProvider.overrideWith((ref) async => store),
        quickReconnect,
        apiProvider.overrideWith((ref) {
          final client = SlimmApi(
            baseUrl: server.baseUrl,
            session: ref.watch(sessionProvider),
            httpClient: router.build(),
          );
          ref.onDispose(client.close);
          return client;
        }),
      ],
    );
    await tester.pumpWidget(const SizedBox.shrink());

    await tester.runAsync(() async {
      container.read(syncControllerProvider.notifier);
      container.read(sessionProvider).set(_tokens);
      for (var i = 0; i < 200; i++) {
        if (container.read(syncControllerProvider) == SyncStatus.live) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });

    expect(container.read(syncControllerProvider), SyncStatus.live);
    expect(asked.take(2), [0, 2]);
    expect(
      (await tester.runAsync(
        () => store.watchChannel('c1').first,
      ))!.map((m) => m.id),
      ['m1'],
    );

    container.dispose();
    await tester.pump();
    await tester.runAsync(server.close);
    await db.close();
  });
}
