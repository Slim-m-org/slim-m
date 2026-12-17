// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The wire for a module's web app (decision 0149): the list and the session.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

SlimmApi _api(Future<http.Response> Function(http.Request request) handler) =>
    SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u1',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient(handler),
    );

http.Response _json(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  test('the list reads each app and skips what is not one', () async {
    late http.Request seen;
    final api = _api((request) async {
      seen = request;
      return _json({
        'apps': [
          {
            'module_id': 'arena',
            'title': 'Low Poly Arena',
            'max_players': 12,
            'playing': 3,
          },
          {'title': 'no id'},
          'junk',
        ],
      });
    });
    final apps = await api.channelWebApps('c1');
    expect(seen.method, 'GET');
    expect(seen.url.path, '/channels/c1/web-apps');
    expect(apps, hasLength(1));
    expect(
      (apps.single.moduleId, apps.single.title, apps.single.maxPlayers),
      ('arena', 'Low Poly Arena', 12),
    );
    expect(apps.single.playing, 3);
  });

  test('a list that is not a list is empty', () async {
    expect(await _api((_) async => _json({'apps': 4})).channelWebApps('c'),
        isEmpty);
    expect(await _api((_) async => _json([])).channelWebApps('c'), isEmpty);
  });

  test('a session posts to the module and keeps the ticket', () async {
    late http.Request seen;
    final api = _api((request) async {
      seen = request;
      return _json({
        'page_path': '/web-apps/arena/abc',
        'socket_path': '/web-apps/socket',
        'ticket': 'tk',
        'expires_at_ms': 1700000000000,
      });
    });
    final session = await api.openWebAppSession('c1', 'arena');
    expect(seen.method, 'POST');
    expect(seen.url.path, '/channels/c1/web-apps/arena/sessions');
    expect(session.pagePath, '/web-apps/arena/abc');
    expect(session.socketPath, '/web-apps/socket');
    expect(session.ticket, 'tk');
    expect(session.expiresAtMs, 1700000000000);
  });

  test('a session never prints its ticket', () {
    final session = WebAppSession.tryParse({
      'page_path': '/p',
      'socket_path': '/s',
      'ticket': 'secret-ticket',
      'expires_at_ms': 1,
    })!;
    expect(session.toString(), isNot(contains('secret-ticket')));
  });

  test('an unreadable session is a transport failure', () async {
    final api = _api((_) async => _json({'page_path': '/p'}));
    await expectLater(
      api.openWebAppSession('c1', 'arena'),
      throwsA(isA<TransportException>()),
    );
  });
}
