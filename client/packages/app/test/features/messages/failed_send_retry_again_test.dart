// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A resend pass skipped because one is running runs again; the backoff path leaves refused sends alone.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/failed_send_retry.dart';
import 'package:slimm_app/src/features/messages/providers/message_actions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

class _Rig {
  _Rig(this.store, this.container, this.posted);
  final MessageStore store;
  final ProviderContainer container;
  final List<String> posted;
}

Future<_Rig> _rig({Completer<void>? firstGate}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await store.upsertChannels([
    const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
  ]);
  final posted = <String>[];
  var first = true;
  final client = MockClient((request) async {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    posted.add(body['id'] as String);
    if (first && firstGate != null) {
      first = false;
      await firstGate.future;
    }
    return http.Response(
      jsonEncode({
        'id': body['id'],
        'channel_id': 'c1',
        'author_id': 'bob',
        'author_display_name': 'Bob',
        'seq': 1,
        'content': body['content'],
        'created_at': 0,
        'edited_at': null,
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  });
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'bob',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      storeProvider.overrideWith((ref) async => store),
      apiProvider.overrideWith(
        (ref) => api.SlimmApi(
          baseUrl: Uri.parse('https://slim.test'),
          session: ref.watch(sessionProvider),
          httpClient: client,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return _Rig(store, container, posted);
}

Future<void> _failed(MessageStore store, String id, String reason) async {
  await store.addPending(
    id: id,
    channelId: 'c1',
    authorId: 'bob',
    content: 'text $id',
  );
  await store.markFailed(id, reason: reason);
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('a pass requested while one runs goes round again', () async {
    final gate = Completer<void>();
    final rig = await _rig(firstGate: gate);
    await _failed(rig.store, 'm1', 'offline');
    final read = rig.container.read;
    final running = retryFailedSends(read, rig.store, isCurrent: () => true);
    await _until(() => rig.posted.isNotEmpty);

    await _failed(rig.store, 'm2', 'offline');
    await retryFailedSends(read, rig.store, isCurrent: () => true);
    gate.complete();
    await running;

    expect(rig.posted, containsAll(['m1', 'm2']));
    expect(await rig.store.failedMessages(), isEmpty);
  });

  test(
    'the backoff pass resends only unreachable failures; a reconnect all',
    () async {
      final rig = await _rig();
      await _failed(rig.store, 'net', unreachableSendReason);
      await _failed(rig.store, 'refused', 'Slow mode is on.');
      final read = rig.container.read;

      await retryFailedSends(
        read,
        rig.store,
        isCurrent: () => true,
        transportOnly: true,
      );
      expect(rig.posted, ['net']);

      await retryFailedSends(read, rig.store, isCurrent: () => true);
      expect(rig.posted, ['net', 'refused']);
    },
  );
}
