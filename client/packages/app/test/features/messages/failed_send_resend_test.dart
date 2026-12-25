// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A send that failed on a socket that stayed up is resent once the server answers, with no reconnect to ride.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/failed_send_resender.dart';
import 'package:slimm_app/src/features/messages/providers/message_actions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

void main() {
  final fails = <String, http.Response Function()>{
    'that could not reach the server': () =>
        throw http.ClientException('offline'),
    'that a busy server put off': () => http.Response(
      '{"error":"this Space cannot answer right now","retry_after_seconds":4}',
      503,
      headers: {'content-type': 'application/json'},
    ),
  };
  for (final MapEntry(key: name, value: fail) in fails.entries) {
    test('a send $name is resent once, under its id', () async {
      final db = SlimmDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = MessageStore(db);
      await store.upsertChannels([
        const api.Channel(
          id: 'c1',
          name: 'general',
          kind: 'text',
          createdAt: 0,
        ),
      ]);

      var networkUp = false;
      var refused = 0;
      final posted = <String>[];
      final client = MockClient((request) async {
        if (!networkUp) {
          if (request.url.path.endsWith('/messages')) refused++;
          return fail();
        }
        posted.add((jsonDecode(request.body) as Map)['id'] as String);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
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
          failedSendResendStepProvider.overrideWithValue(
            const Duration(milliseconds: 30),
          ),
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

      await sendOptimistically(
        container.read,
        id: 'm1',
        channelId: 'c1',
        authorId: 'bob',
        content: 'sent while offline',
      );
      expect((await store.failedMessages()).map((m) => m.id), ['m1']);

      // The send itself and two resends fail first: a resend that fails must arm the next one.
      for (var i = 0; i < 400 && refused < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      expect(refused, greaterThanOrEqualTo(3), reason: 'resends stopped');
      expect(posted, isEmpty);
      expect(await store.failedMessages(), hasLength(1));

      networkUp = true;
      // A retry already in flight when the network returns still fails, so wait for the send itself, not for an empty failed list.
      for (var i = 0; i < 400 && posted.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(await store.failedMessages(), isEmpty);
      expect(posted, ['m1'], reason: 'resent once, with the original id');
    });
  }
}
