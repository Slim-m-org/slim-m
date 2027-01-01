// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The refresh ahead of a call when things go wrong around it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_api/src/client_transport.dart';
import 'package:test/test.dart';

class Server {
  final log = <String>[];
  String live = 'live-0';
  int n = 0;
  int concurrent = 0;
  int most = 0;
  Duration refreshTakes = const Duration(milliseconds: 100);
  bool refreshHangs = false;
  http.Response Function()? refreshAnswer;
  Duration lasts = const Duration(minutes: 15);
  Duration deviceAhead = Duration.zero;
  final spent = <String>[];
  http.Response? Function(http.Request r)? on;

  Future<http.Response> handle(http.Request r) async {
    log.add('${r.method} ${r.url.path}');
    if (r.url.path == '/auth/refresh') {
      concurrent++;
      most = concurrent > most ? concurrent : most;
      spent.add((jsonDecode(r.body) as Map<String, dynamic>)['refresh_token']
          as String);
      if (refreshHangs) await Completer<void>().future;
      await Future<void>.delayed(refreshTakes);
      concurrent--;
      if (refreshAnswer case final a?) return a();
      live = 'live-${++n}';
      return http.Response(
          jsonEncode({
            'user_id': 'u',
            'access_token': live,
            'refresh_token': 'r-$n',
            'access_expires_at': clockNow()
                .subtract(deviceAhead)
                .add(lasts)
                .millisecondsSinceEpoch,
          }),
          200);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (r.headers['authorization'] != 'Bearer $live') {
      return http.Response('{"code":"token_expired"}', 401);
    }
    return on?.call(r) ?? http.Response('[]', 200);
  }

  late DateTime Function() clockNow;
}

(SlimmApi, SessionStore) make(Server s, DateTime Function() now) {
  s.clockNow = now;
  final store = SessionStore(
    now: now,
    tokens: const TokenPair(
      userId: 'u',
      accessToken: 'old',
      refreshToken: 'r-0',
      accessExpiresAt: 1000,
    ),
  );
  return (
    SlimmApi(
        baseUrl: Uri.parse('https://slim.test'),
        session: store,
        httpClient: MockClient(s.handle)),
    store
  );
}

void run(void Function(FakeAsync a, Server s, SlimmApi api, SessionStore st) f,
        {void Function(Server s)? setUp}) =>
    fakeAsync((a) {
      final s = Server();
      setUp?.call(s);
      final start = DateTime.utc(2026, 12, 29);
      final (api, st) = make(s, () => start.add(a.elapsed));
      f(a, s, api, st);
    });

void main() {
  test('reads, writes and bytes at once share one refresh, writes go once', () {
    run((a, s, api, st) {
      for (var i = 0; i < 8; i++) {
        unawaited(api.listChannels());
      }
      unawaited(api.ackTranscriptionNotice());
      unawaited(api.fetchBytes('/x'));
      a.elapse(const Duration(seconds: 5));
      expect(s.spent, ['r-0']);
      expect(s.most, 1);
      expect(s.log.where((l) => l.contains('ack')), hasLength(1));
      expect(s.log, hasLength(11));
    });
  });

  test('signed out while the refresh is under way sends nothing after', () {
    run((a, s, api, st) {
      final errors = <Object>[];
      for (var i = 0; i < 3; i++) {
        api.listChannels().then<void>((_) {}, onError: errors.add);
      }
      a.elapse(const Duration(milliseconds: 50));
      st.clear();
      a.elapse(const Duration(minutes: 3));
      expect(s.log, ['POST /auth/refresh']);
      expect(errors, everyElement(isA<UnauthorizedException>()));
      expect(errors, hasLength(3));
      expect(st.isSignedIn, isFalse);
    });
  });

  test('a refresh nobody answers fails the reads and leaves the sign-in', () {
    run(setUp: (s) => s.refreshHangs = true, (a, s, api, st) {
      final errors = <Object>[];
      api.listChannels().then<void>((_) {}, onError: errors.add);
      a.elapse(const Duration(seconds: 50));
      expect(errors.single, isA<TransportException>());
      expect(st.isSignedIn, isTrue);
      s.refreshHangs = false;
      Object? got;
      unawaited(api.listChannels().then((v) => got = v));
      a.elapse(const Duration(seconds: 2));
      expect(got, isEmpty);
    });
  });

  for (final status in [429, 500, 502, 503]) {
    test('a refresh answered $status', () {
      run(setUp: (s) => s.refreshAnswer = () => http.Response('{}', status),
          (a, s, api, st) {
        final errors = <Object>[];
        for (var i = 0; i < 6; i++) {
          api.listChannels().then<void>((_) {}, onError: errors.add);
        }
        a.elapse(const Duration(minutes: 1));
        expect(errors, hasLength(6));
        expect(st.isSignedIn, isTrue);
        expect(s.most, 1);
      });
    });
  }

  test('a clock hours ahead refreshes once a token, not once a call', () {
    run(setUp: (s) => s.deviceAhead = const Duration(hours: 5),
        (a, s, api, st) {
      for (var i = 0; i < 40; i++) {
        unawaited(api.listChannels());
        a.elapse(const Duration(seconds: 10));
      }
      expect(s.spent, hasLength(1));
    });
  });

  test(
      'a clock a little short of a token\'s life ahead does not keep refreshing',
      () {
    const ahead = Duration(minutes: 14, seconds: 30);
    run(setUp: (s) => s.deviceAhead = ahead, (a, s, api, st) {
      for (var i = 0; i < 40; i++) {
        unawaited(api.listChannels());
        a.elapse(const Duration(seconds: 10));
      }
      expect(s.spent, hasLength(1));
    });
  });

  test('a clock hours behind falls back to the 401', () {
    run(setUp: (s) => s.deviceAhead = const Duration(hours: -5),
        (a, s, api, st) {
      unawaited(api.listChannels());
      a.elapse(const Duration(seconds: 2));
      s.live = 'expired-now';
      Object? got;
      unawaited(api.listChannels().then((v) => got = v));
      a.elapse(const Duration(seconds: 2));
      expect(got, isEmpty);
      expect(s.spent, ['r-0', 'r-1']);
    });
  });

  test('odd Retry-After values neither hang nor throw oddly', () {
    for (final (header, tries) in [
      ('0', 4),
      ('-5', null),
      ('99999999999999999999', null),
      ('5', 4),
      ('6', 1),
      ('abc', 1),
      ('1.5', null),
    ]) {
      run((a, s, api, st) {
        s.on =
            (r) => http.Response('{}', 429, headers: {'retry-after': header});
        Object? error;
        api.listChannels().then<void>((_) {}, onError: (Object e) {
          error = e;
        });
        a.elapse(const Duration(minutes: 5));
        final asked = s.log.where((l) => l == 'GET /channels').length;
        expect(error, isA<RateLimitedException>());
        if (tries != null) expect(asked, tries);
      });
    }
  });

  test('a refused upload is sent once', () {
    run((a, s, api, st) {
      s.on = (r) => http.Response('{}', 429, headers: {'retry-after': '1'});
      Object? error;
      api
          .send('PUT', '/me/avatar', bytes: Uint8List(4))
          .then<void>((_) {}, onError: (Object e) => error = e);
      a.elapse(const Duration(minutes: 1));
      expect(error, isA<RateLimitedException>());
      expect(s.log.where((l) => l.startsWith('PUT')), hasLength(1));
    });
  });
}
