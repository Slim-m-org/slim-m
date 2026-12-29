// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A burst of requests after a night asleep: one refresh ahead of it, and a
/// read refused for asking too often asked again when the server said.
library;

import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

const _hour = Duration(hours: 1);

class _Server {
  /// What each request but the refresh meets, first come first served; then all is well.
  final refusals = <http.Response>[];
  final asked = <String>[];
  int unauthorized = 0;
  int refreshes = 0;
  String live = 'fresh-0';

  /// The refresh's answer when it is not a new pair.
  http.Response? refreshRefusal;

  /// How long a new token lasts by this device's clock, negative when that runs ahead.
  Duration lasts = _hour;

  Future<http.Response> handle(http.Request request) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final path = request.url.path;
    if (path == '/auth/refresh') {
      refreshes++;
      if (refreshRefusal case final refused?) return refused;
      live = 'fresh-$refreshes';
      return http.Response(
        jsonEncode({
          'user_id': 'user-1',
          'access_token': live,
          'refresh_token': 'refresh-$refreshes',
          'access_expires_at': DateTime.now().add(lasts).millisecondsSinceEpoch,
        }),
        200,
      );
    }
    asked.add('${request.method} $path');
    if (request.headers['authorization'] != 'Bearer $live') {
      unauthorized++;
      return http.Response('{"code":"token_expired"}', 401);
    }
    return refusals.isEmpty ? http.Response('[]', 200) : refusals.removeAt(0);
  }
}

SlimmApi _api(_Server server, {Duration expires = _hour}) => SlimmApi(
      baseUrl: Uri.parse('https://slim.test'),
      session: SessionStore(
        tokens: TokenPair(
          userId: 'user-1',
          accessToken: expires.isNegative ? 'lapsed' : 'fresh-0',
          refreshToken: 'refresh-0',
          accessExpiresAt: DateTime.now().add(expires).millisecondsSinceEpoch,
        ),
      ),
      httpClient: MockClient(server.handle),
    );

http.Response _busy(int seconds) => http.Response(
      '{"error":"rate limited","retry_after_seconds":$seconds}',
      429,
      headers: {'retry-after': '$seconds'},
    );

void main() {
  group('a lapsed token', () {
    test('is refreshed once ahead of the whole burst', () async {
      final server = _Server();
      final api = _api(server, expires: -_hour);
      await Future.wait([for (var i = 0; i < 12; i++) api.listChannels()]);

      expect(server.refreshes, 1);
      expect(server.unauthorized, 0);
      expect(server.asked, hasLength(12));
    });

    test('that still holds is left alone', () async {
      final server = _Server();
      await _api(server).listChannels();
      expect(server.refreshes, 0);
    });

    test('goes out as it is when the server is too busy to refresh', () async {
      final server = _Server()
        ..refreshRefusal = _busy(9)
        ..live = 'lapsed';
      await _api(server, expires: -_hour).listChannels();
      expect(server.asked, ['GET /channels']);
    });

    test('ends the session when the server no longer knows it', () async {
      final server = _Server()
        ..refreshRefusal = http.Response('{"code":"session_signed_out"}', 401);
      final api = _api(server, expires: -_hour);
      await expectLater(
          api.listChannels(), throwsA(isA<UnauthorizedException>()));
      expect(server.asked, isEmpty);
      expect(api.session.isSignedIn, isFalse);
    });

    test('is not suspected twice on a device whose clock runs ahead', () async {
      final server = _Server()..lasts = -_hour;
      final api = _api(server, expires: -_hour);
      await api.listChannels();
      await api.listChannels();
      await api.listChannels();
      expect(server.refreshes, 1);
      expect(server.unauthorized, 0);
    });
  });

  group('a request refused for asking too often', () {
    /// Runs [call] on a clock and answers what it ended with after [within].
    Object? outcome(
      _Server server,
      Future<Object?> Function(SlimmApi api) call, {
      Duration within = const Duration(seconds: 30),
      void Function(SlimmApi api)? after1s,
    }) =>
        fakeAsync((async) {
          final api = _api(server);
          Object? ended;
          call(api).then<void>((v) => ended = v ?? 'done', onError: (Object e) {
            ended = e;
          });
          async.elapse(const Duration(milliseconds: 900));
          expect(ended, isNot(isA<List<Object?>>()), reason: 'too soon');
          after1s?.call(api);
          async.elapse(within);
          return ended;
        });

    test('is asked again after the wait the server named', () {
      final server = _Server()..refusals.addAll([_busy(1), _busy(1)]);
      expect(outcome(server, (api) => api.listChannels()), isEmpty);
      expect(server.asked, hasLength(3));
    });

    test('is given up after three more tries, and says it waited', () {
      final server = _Server()
        ..refusals.addAll([for (var i = 0; i < 9; i++) _busy(1)]);
      final ended = outcome(server, (api) => api.listChannels());
      expect(
          ended,
          isA<RateLimitedException>()
              .having((e) => e.waitedOut, 'waited', true));
      expect(server.asked, hasLength(4));
    });

    test('is the caller\'s when the wait is long or not named', () {
      for (final refusal in [_busy(60), http.Response('{}', 429)]) {
        final server = _Server()..refusals.add(refusal);
        final ended = outcome(server, (api) => api.listChannels());
        expect(
            ended,
            isA<RateLimitedException>()
                .having((e) => e.waitedOut, 'waited', false));
        expect(server.asked, hasLength(1));
      }
    });

    test('is never repeated when it writes', () {
      final server = _Server()..refusals.add(_busy(1));
      final ended = outcome(server, (api) => api.ackTranscriptionNotice());
      expect(ended, isA<RateLimitedException>());
      expect(server.asked, hasLength(1));
    });

    test('is not repeated for somebody who signed out meanwhile', () {
      final server = _Server()..refusals.add(_busy(1));
      final ended = outcome(
        server,
        (api) => api.listChannels(),
        after1s: (api) => api.session.clear(),
      );
      expect(ended, isA<RateLimitedException>());
      expect(server.asked, hasLength(1));
    });
  });
}
