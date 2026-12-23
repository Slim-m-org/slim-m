// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A failed send the person discards or retries mid-pass is never posted by the pass.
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
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

class _Rig {
  _Rig(this.store, this.container, this.posted, this.gates);
  final MessageStore store;
  final ProviderContainer container;
  final List<String> posted;
  final List<Completer<void>> gates;
}

Future<_Rig> _rig({required List<String> failedIds}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await store.upsertChannels([
    const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
  ]);
  for (final id in failedIds) {
    await store.addPending(
      id: id,
      channelId: 'c1',
      authorId: 'bob',
      content: 'text $id',
    );
    await store.markFailed(id, reason: 'offline');
  }
  final posted = <String>[];
  final gates = <Completer<void>>[];
  final client = MockClient((request) async {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    posted.add(body['id'] as String);
    if (gates.isEmpty) {
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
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
  return _Rig(store, container, posted, gates);
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test(
    'a message discarded while an earlier resend is in flight is not posted',
    () async {
      final rig = await _rig(failedIds: ['m1', 'm2']);
      final pass = retryFailedSends(
        rig.container.read,
        rig.store,
        isCurrent: () => true,
      );
      await _until(() => rig.posted.isNotEmpty);
      final first = rig.posted.single;
      final second = first == 'm1' ? 'm2' : 'm1';

      await rig.store.discardUnsent(second);
      rig.gates.single.complete();
      await pass;

      expect(rig.posted, [first], reason: 'the discarded message never posts');
      final ids = (await rig.store.db.select(rig.store.db.messages).get()).map(
        (m) => m.id,
      );
      expect(ids, isNot(contains(second)));
    },
  );

  test('a failed send another account left behind is not posted', () async {
    final rig = await _rig(failedIds: ['mine']);
    await rig.store.addPending(
      id: 'theirs',
      channelId: 'c1',
      authorId: 'alice',
      content: 'text theirs',
    );
    await rig.store.markFailed('theirs', reason: 'offline');

    final pass = retryFailedSends(
      rig.container.read,
      rig.store,
      isCurrent: () => true,
    );
    await _until(() => rig.posted.isNotEmpty);
    rig.gates.single.complete();
    await pass;

    expect(rig.posted, ['mine']);
  });
}
