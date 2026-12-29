// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An app started with the server away reads what it could not once the server is back.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/channels/providers/channel_history.dart';
import 'package:slimm_app/src/features/channels/providers/mounted_channels.dart';
import 'package:slimm_app/src/features/channels/providers/pins_controller.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart' show MessageStore, SlimmDatabase;
import 'package:slimm_platform/testing.dart';

import '../support/quick_reconnect.dart';
import '../support/sync_harness.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _message = {
  'id': 'm1',
  'channel_id': 'c1',
  'author_id': 'alice',
  'author_display_name': 'Alice',
  'seq': 1,
  'content': 'hi',
  'created_at': 0,
  'edited_at': null,
  'reactions': [
    {'emoji': ':party:', 'count': 2, 'reacted': false},
  ],
};

void main() {
  for (final isRetryOnly in [false, true]) {
    testWidgets(
      isRetryOnly
          ? 'Retry brings back what the open never read'
          : 'the first connection after a start with the server away',
      (tester) => _startedAway(tester, isRetryOnly: isRetryOnly),
    );
  }
  testWidgets(
    'a member pane beside a channel, with nothing else reading members',
    (tester) => _startedAway(tester, isRetryOnly: false, isPaneOnly: true),
  );
}

Future<void> _startedAway(
  WidgetTester tester, {
  required bool isRetryOnly,
  bool isPaneOnly = false,
}) async {
  var isAway = true;
  final db = SlimmDatabase(NativeDatabase.memory());
  final store = MessageStore(db);
  final server = (await tester.runAsync(SyncTestServer.start))!;
  await tester.pump();
  answer(Object body) =>
      isAway ? http.Response('{"error":"away"}', 503) : jsonResponse(body);
  var pinReads = 0;
  final router = RestRouter()
    ..on(
      'GET',
      '/channels/c1/messages',
      (request) => answer(
        request.url.queryParameters.containsKey('before') ? [] : [_message],
      ),
    )
    ..on('GET', '/channels/c1/pins', (_) {
      pinReads++;
      return answer(<dynamic>[]);
    })
    ..on('GET', '/members', (_) => answer(<dynamic>[]))
    ..on('GET', '/roles', (_) => answer(<dynamic>[]))
    ..on('GET', '/channels/c1/threads', (_) => answer(<dynamic>[]))
    ..on('POST', '/sync', (_) => answer({'scopes': <dynamic>[]}))
    ..on(
      'POST',
      '/auth/ws-ticket',
      (_) => isRetryOnly
          ? http.Response('{"error":"no socket"}', 503)
          : answer({'ticket': 'tix', 'expires_at': 0}),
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
  final history = channelHistoryProvider('c1');
  await tester.runAsync(() async {
    if (!isRetryOnly) container.read(syncControllerProvider.notifier);
    container.read(sessionProvider).set(_tokens);
    container.listen(pinsControllerProvider('c1'), (_, _) {});
    if (!isPaneOnly) container.listen(membersProvider, (_, _) {});
    container.listen(channelMembersProvider('c1'), (_, _) {});
    container.listen(rolesProvider, (_, _) {});
    container.listen(threadsListProvider('c1'), (_, _) {});
    // What an opened channel does, over a row the last run left in the store.
    container.read(mountedChannelsProvider).register('c1');
    await container.read(history.notifier).hydrate();
    container.read(history.notifier).syncOldest(1);
    await container.read(history.notifier).loadOlder();
  });
  expect(container.read(history).failed, isTrue, reason: 'the control');

  isAway = false;
  await tester.runAsync(() async {
    if (isRetryOnly) await container.read(history.notifier).retry();
    for (var i = 0; i < 300 && !isRetryOnly; i++) {
      if (container.read(syncControllerProvider) == SyncStatus.live) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
  });
  final isLive =
      isRetryOnly || container.read(syncControllerProvider) == SyncStatus.live;
  final isPinsFailed = container.read(pinsControllerProvider('c1')).failed;
  final hasMembers = isPaneOnly || container.read(membersProvider).hasValue;
  final hasRoster = container.read(channelMembersProvider('c1')).hasValue;
  final hasRoles = container.read(rolesProvider).hasValue;
  final hasThreads = container.read(threadsListProvider('c1')).hasValue;
  final reactions = container.read(messageExtrasProvider)['m1']?.reactions;
  final isStillFailed = container.read(history).failed;
  container.dispose();
  await tester.pump();
  await tester.runAsync(server.close);
  await db.close();
  expect(isLive, isTrue, reason: 'the control');
  expect(reactions, isNotEmpty);
  expect(isStillFailed, isFalse);
  if (isRetryOnly) return;
  expect(isPinsFailed, isFalse);
  expect(hasMembers, isTrue);
  expect(hasRoster, isTrue);
  expect(hasRoles, isTrue);
  expect(hasThreads, isTrue);
  expect(pinReads, 2, reason: 'once while away, once after');
}
