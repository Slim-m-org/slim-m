// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('a channel is asked whether older messages are still copied', () async {
    late http.Request asked;
    final api = SlimmApi(
      baseUrl: Uri.parse('http://server.test'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient((request) async {
        asked = request;
        return http.Response(jsonEncode({'is_copying': true}), 200);
      }),
    );
    expect(await api.isHistoryCopying('channel-1'), isTrue);
    expect(asked.method, 'GET');
    expect(asked.url.path, '/channels/channel-1/history-copy');
  });
}
