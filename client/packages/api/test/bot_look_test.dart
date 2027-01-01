// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('a bot\'s pictures go to the bot\'s own routes', () async {
    final seen = <String>[];
    final api = SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u1',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 4102444800000,
        ),
      ),
      httpClient: MockClient((request) async {
        seen.add(
          '${request.method} ${request.url.path} ${request.bodyBytes.length}',
        );
        if (request.method == 'DELETE') return http.Response('', 204);
        return http.Response(
          jsonEncode({
            'id': 'b',
            'username': 'b',
            'display_name': 'b',
            'created_at': 0,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    expect((await api.uploadBotAvatar('b', [1, 2])).id, 'b');
    await api.uploadBotBanner('b', [1, 2, 3]);
    await api.deleteBotAvatar('b');
    await api.deleteBotBanner('b');
    await api.uploadBotCallTilePicture('b', [1]);
    await api.deleteBotCallTilePicture('b');

    expect(seen, [
      'POST /bots/b/avatar 2',
      'POST /bots/b/banner 3',
      'DELETE /bots/b/avatar 0',
      'DELETE /bots/b/banner 0',
      'POST /bots/b/call-tile-picture 1',
      'DELETE /bots/b/call-tile-picture 0',
    ]);
  });

  test('a picture\'s version is part of its address', () async {
    final seen = <String>[];
    final api = SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u1',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 4102444800000,
        ),
      ),
      httpClient: MockClient((request) async {
        seen.add('${request.url.path}?${request.url.query}');
        return http.Response.bytes([1], 200);
      }),
    );

    await api.fetchAvatar('u2', version: 7);
    await api.fetchBanner('u2', version: 8);
    await api.fetchCallTilePicture('u2', version: 9);

    expect(seen, [
      '/users/u2/avatar?v=7',
      '/users/u2/banner?v=8',
      '/users/u2/call-tile-picture?v=9',
    ]);
  });
}
