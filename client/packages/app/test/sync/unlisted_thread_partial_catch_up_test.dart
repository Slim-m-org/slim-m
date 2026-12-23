// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A later page failing must not lose the pages already read, whose cursors have moved on.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/sync/providers/unlisted_thread_catch_up.dart';

Map<String, dynamic> _reply(int seq) => {
  'id': 't$seq',
  'channel_id': 'thread-1',
  'author_id': 'alice',
  'author_display_name': 'Alice',
  'seq': seq,
  'content': 'reply $seq',
  'created_at': 0,
  'edited_at': null,
};

void main() {
  test('pages read before a failure are still handed over', () async {
    var requests = 0;
    final api = SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'self',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient((request) async {
        if (++requests > 1) return http.Response('{}', 503);
        return http.Response(
          jsonEncode({
            'scopes': [
              {
                'channel_id': 'thread-1',
                'messages': [_reply(2), _reply(3)],
                'has_more': true,
                'reset': false,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final catchUp = UnlistedThreadCatchUp()
      ..noteLive(Message.fromJson(_reply(1)));

    final missed = await catchUp.missed(api);

    expect(missed.messages.map((m) => m.id), ['t2', 't3']);
  });

  test('the cursors stay put until the messages were kept', () async {
    final asked = <int>[];
    final api = SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'self',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient((request) async {
        final scopes = (jsonDecode(request.body) as Map)['scopes'] as List;
        final after = (scopes.single as Map)['after_seq'] as int;
        asked.add(after);
        return http.Response(
          jsonEncode({
            'scopes': [
              {
                'channel_id': 'thread-1',
                'messages': [_reply(after + 1)],
                'has_more': false,
                'reset': false,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final catchUp = UnlistedThreadCatchUp()
      ..noteLive(Message.fromJson(_reply(1)));

    await catchUp.missed(api);
    final again = await catchUp.missed(api);
    again.commit();
    final after = await catchUp.missed(api);

    expect(asked, [1, 1, 2]);
    expect(after.messages.map((m) => m.id), ['t3']);
  });
}
