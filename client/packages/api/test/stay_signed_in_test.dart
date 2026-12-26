// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Only a server saying that this sign-in is over signs somebody out (decision 0162).
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_api/src/session_store.dart'
    show refusalStands, storageDeadline;
import 'package:test/test.dart';

TokenPair _pair(int n, {Duration renewed = Duration.zero}) => TokenPair(
      userId: 'me',
      accessToken: 'access-$n',
      refreshToken: 'refresh-$n',
      accessExpiresAt: DateTime.now().subtract(renewed).millisecondsSinceEpoch,
    );

SlimmApi _api(SessionStore session, MockClientHandler answer) {
  final api = SlimmApi(
    baseUrl: Uri.parse('http://localhost:8080'),
    session: session,
    httpClient: MockClient(answer),
  );
  addTearDown(api.close);
  return api;
}

http.Response _refusal(String? code) => http.Response(
    jsonEncode({
      'error': 'invalid credentials',
      if (code != null) 'code': code,
    }),
    401);

http.Response _rotated(int n) =>
    http.Response(jsonEncode(_pair(n).toJson()), 200);

class _Shared implements SessionSync {
  _Shared(this._read);

  final TokenPair? Function() _read;

  @override
  Future<T> exclusive<T>(Future<T> Function() body) => body();

  @override
  Future<TokenPair?> readStored() async => _read();
}

void main() {
  final harmless = <String, http.Response>{
    'an HTML 401 of a login page': http.Response('<html>Sign in</html>', 401),
    'a JSON 401 of a proxy': http.Response('{"error":"unauthorized"}', 401),
    'an empty 401': http.Response('', 401),
    'a database that does not know the token': _refusal('session_unknown'),
    'a request that lost its cookie': _refusal('session_cookie_missing'),
    'a reason this build does not know': _refusal('session_something_new'),
    'an HTML 502': http.Response('<html>', 502),
    'an HTML 503': http.Response('<html>', 503),
    'an HTML 504': http.Response('<html>', 504),
    'a web page with 200': http.Response('<html>', 200),
    'a full disk': http.Response('{"error":"internal error"}', 500),
    'a rate limit': http.Response('{"error":"slow down and retry"}', 429),
  };
  for (final MapEntry(key: name, value: answer) in harmless.entries) {
    test('$name to a refresh keeps the sign-in', () async {
      final session = SessionStore(tokens: _pair(1));
      final api = _api(session, (_) async => answer);

      await expectLater(api.refresh(), throwsA(isA<ApiException>()));

      expect(session.tokens?.refreshToken, 'refresh-1');
      expect(session.lastEnd, isNull);
    });
  }

  final ends = {
    'session_signed_out': SessionEnd.signedOut,
    'session_reused': SessionEnd.reused,
    'account_deleted': SessionEnd.accountDeleted,
    null: SessionEnd.refused,
  };
  for (final MapEntry(key: code, value: end) in ends.entries) {
    test('${code ?? 'an older server'} signs out and says why', () async {
      final session = SessionStore(tokens: _pair(1));
      final api = _api(session, (_) async => _refusal(code));

      await expectLater(api.refresh(), throwsA(isA<UnauthorizedException>()));

      expect(session.isSignedIn, isFalse);
      expect(session.lastEnd, end);
    });
  }

  test('expired ends an old sign-in, not one renewed days ago', () async {
    for (final (renewed, signedIn) in [
      (const Duration(days: 31), false),
      (const Duration(days: 2), true),
    ]) {
      final session = SessionStore(tokens: _pair(1, renewed: renewed));
      final api = _api(session, (_) async => _refusal('session_expired'));

      await expectLater(api.refresh(), throwsA(isA<UnauthorizedException>()));

      expect(session.isSignedIn, signedIn, reason: '$renewed');
    }
  });

  test('a sign-in whose 30 days are over ends once the server has swept it',
      () async {
    for (final code in ['session_unknown', 'session_cookie_missing']) {
      for (final (days, signedIn) in [(31, false), (29, true)]) {
        final session =
            SessionStore(tokens: _pair(1, renewed: Duration(days: days)));
        final api = _api(session, (_) async => _refusal(code));

        await expectLater(api.refresh(), throwsA(isA<UnauthorizedException>()));

        expect(session.isSignedIn, signedIn, reason: '$code, $days days');
        expect(session.lastEnd, signedIn ? isNull : SessionEnd.expired);
      }
    }
  });

  test('a cookie gone together with the stored sign-in is another tab\'s end',
      () async {
    for (final stored in [null, _pair(1)]) {
      final session =
          SessionStore(tokens: _pair(1), sync: _Shared(() => stored));
      final api =
          _api(session, (_) async => _refusal('session_cookie_missing'));

      await expectLater(api.refresh(), throwsA(isA<UnauthorizedException>()));

      expect(session.isSignedIn, stored != null);
      expect(session.lastEnd, stored != null ? isNull : SessionEnd.otherTab);
    }
  });

  test('a refusal that ends nothing is not asked for again at once, then is',
      () {
    fakeAsync((async) {
      var refreshes = 0;
      var known = false;
      final began = DateTime.now();
      final session = SessionStore(
        tokens: _pair(1),
        now: () => began.add(async.elapsed),
      );
      final api = _api(session, (request) async {
        if (request.url.path == '/auth/refresh') {
          refreshes++;
          return known ? _rotated(2) : _refusal('session_unknown');
        }
        final live = request.headers['authorization'] == 'Bearer access-2';
        return live ? http.Response('[]', 200) : _refusal('token_invalid');
      });
      Future<void> list() =>
          api.listChannels().then((_) {}, onError: (Object _) {});

      for (var i = 0; i < 5; i++) {
        list();
        async.flushMicrotasks();
      }
      expect(refreshes, 1);

      known = true;
      async.elapse(refusalStands);
      list();
      async.flushMicrotasks();
      expect(refreshes, 2);
      expect(session.tokens?.accessToken, 'access-2');
    });
  });

  test('no request uses a new token before it is stored', () async {
    final stored = <String?>[];
    final gate = Completer<void>();
    final used = <String?>[];
    final session = SessionStore(
      tokens: _pair(1),
      onChange: (tokens) async {
        await gate.future;
        stored.add(tokens?.refreshToken);
      },
    );
    final api = _api(session, (request) async {
      if (request.url.path == '/auth/refresh') return _rotated(2);
      final bearer = request.headers['authorization'];
      if (bearer != 'Bearer access-2') return _refusal('token_expired');
      used.add(stored.lastOrNull);
      return http.Response('[]', 200);
    });

    final first = api.listChannels();
    await Future<void>.delayed(Duration.zero);
    final second = api.listChannels();
    await Future<void>.delayed(Duration.zero);
    expect(used, isEmpty);
    gate.complete();
    await Future.wait([first, second]);

    expect(used, ['refresh-2', 'refresh-2']);
    expect(stored, ['refresh-2'], reason: 'one write for one rotation');
  });

  test('a failed write is repeated until the newest pair has landed', () {
    fakeAsync((async) {
      TokenPair? stored = _pair(1);
      var full = true;
      final session = SessionStore(
        tokens: _pair(1),
        onChange: (tokens) async {
          if (full) throw StateError('disk full');
          stored = tokens;
        },
      );
      final api = _api(session, (_) async => _rotated(2));

      api.refresh();
      async.elapse(const Duration(minutes: 2));
      expect(stored?.refreshToken, 'refresh-1');
      expect(session.tokens?.refreshToken, 'refresh-2');

      full = false;
      async.elapse(const Duration(minutes: 6));
      expect(stored?.refreshToken, 'refresh-2');
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('the older pair left behind by a failed write is never taken up again',
      () async {
    final session = SessionStore(
      tokens: _pair(1),
      onChange: (_) async => throw StateError('locked'),
      sync: _Shared(() => _pair(1)),
    );
    addTearDown(session.dispose);
    final sent = <Object?>[];
    final api = _api(session, (request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      sent.add(body['refresh_token']);
      return _rotated(sent.length + 1);
    });

    await api.refresh();
    await api.refresh();

    expect(sent, ['refresh-1', 'refresh-2']);
  });

  test('a sign-out during the store of a new pair stays signed out', () async {
    final gate = Completer<void>();
    TokenPair? stored = _pair(1);
    final session = SessionStore(
      tokens: _pair(1),
      onChange: (tokens) async {
        await gate.future;
        stored = tokens;
      },
    );
    final api = _api(session, (_) async => _rotated(2));

    final refreshing =
        expectLater(api.refresh(), throwsA(isA<UnauthorizedException>()));
    await Future<void>.delayed(Duration.zero);
    session.clear();
    gate.complete();
    await refreshing;
    await session.settled;

    expect(session.isSignedIn, isFalse);
    expect(stored, isNull);
  });

  test('a store that hangs costs one deadline and not the session', () {
    fakeAsync((async) {
      final session = SessionStore(
        tokens: _pair(1),
        onChange: (_) => Completer<void>().future,
      );
      final api = _api(session, (_) async => _rotated(2));
      var done = false;
      api.refresh().then((_) => done = true);
      async.elapse(storageDeadline + const Duration(seconds: 1));
      expect(done, isTrue);
      expect(session.tokens?.accessToken, 'access-2');
    });
  });
}
