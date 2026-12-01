// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The REST canvas cursor binding sends only what was asked and parses the expiry.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

final _base = Uri.parse('http://localhost:8080');

SlimmApi _api(
    http.Response Function(http.Request) answer, List<http.Request> seen) {
  return SlimmApi(
    baseUrl: _base,
    session: SessionStore(
      tokens: const TokenPair(
        userId: 'u1',
        accessToken: 'access',
        refreshToken: 'refresh',
        accessExpiresAt: 0,
      ),
    ),
    httpClient: MockClient((request) async {
      seen.add(request);
      return answer(request);
    }),
  );
}

void main() {
  test('holdCanvasCursor sends the position and parses the expiry', () async {
    final seen = <http.Request>[];
    final api = _api(
      (_) => http.Response(
        jsonEncode({'ttl_seconds': 20, 'expires_at': 1700000020000}),
        200,
      ),
      seen,
    );
    final held =
        await api.holdCanvasCursor('c1', x: 12.5, y: -4, ttlSeconds: 20);
    expect(seen.single.method, 'PUT');
    expect(seen.single.url.path, '/channels/c1/canvas/cursor');
    expect(
        jsonDecode(seen.single.body), {'x': 12.5, 'y': -4, 'ttl_seconds': 20});
    expect(held.ttlSeconds, 20);
    expect(held.expiresAt.millisecondsSinceEpoch, 1700000020000);
  });

  test('clearCanvasCursor deletes the cursor', () async {
    final seen = <http.Request>[];
    final api = _api((_) => http.Response('', 204), seen);
    await api.clearCanvasCursor('c1');
    expect(seen.single.method, 'DELETE');
    expect(seen.single.url.path, '/channels/c1/canvas/cursor');
  });
}
