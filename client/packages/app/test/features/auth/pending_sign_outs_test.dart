// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An unfinished browser sign-out is finished later, and never ends a newer sign-in.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account.dart'
    show sessionHandleFor;
import 'package:slimm_app/src/features/auth/providers/pending_sign_outs.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_reason_notices.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

final _server = Uri.parse('https://space.example');

class _Server {
  final calls = <String>[];
  bool down = false;
  int refreshStatus = 200;
  String refusal = '{}';
  Completer<void>? holdRefresh;

  Future<http.Response> answer(http.Request request) async {
    calls.add(request.url.path);
    if (down) throw http.ClientException('offline');
    if (request.url.path == '/auth/logout') {
      return http.Response(
        '',
        request.headers['authorization'] == 'Bearer fresh' ? 204 : 400,
      );
    }
    if (request.headers['x-slimm-web-session'] != 'cookie' ||
        request.headers['x-slimm-account'] != 'ann') {
      return http.Response('{}', 400);
    }
    await holdRefresh?.future;
    if (refreshStatus != 200) {
      return http.Response(refusal, refreshStatus);
    }
    return http.Response(
      jsonEncode({
        'user_id': 'ann',
        'access_token': 'fresh',
        'access_expires_at': 9999999999,
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Server server;
  late InMemoryKeyStore keys;
  late StreamController<void> online;

  setUp(() {
    server = _Server();
    keys = InMemoryKeyStore();
    online = StreamController<void>.broadcast(sync: true);
  });

  PendingSignOuts open() => PendingSignOuts(
    keys: keys,
    tabs: CrossTab(),
    cameOnline: () => online.stream,
    client: (baseUrl, session) => api.SlimmApi(
      baseUrl: baseUrl,
      session: session,
      webSession: true,
      httpClient: MockClient(server.answer),
    ),
  );

  void run(void Function(FakeAsync time, PendingSignOuts pending) body) =>
      fakeAsync((time) {
        final pending = open();
        body(time, pending);
        pending.dispose();
        time.flushMicrotasks();
      });

  test('the next launch finishes it with a token from the cookie', () {
    run((time, pending) {
      unawaited(pending.record(_server, 'ann'));
      time.flushMicrotasks();
    });
    run((time, pending) {
      pending.start();
      time.elapse(const Duration(seconds: 1));
      expect(server.calls, ['/auth/refresh', '/auth/logout']);
      expect(pending.waitsFor(_server), isFalse);
    });
    expect(keys.read(pendingSignOutsHandle), completion(isNull));
  });

  test('it is retried until the server answers, and at once on reconnect', () {
    server.down = true;
    run((time, pending) {
      pending.start();
      unawaited(pending.record(_server, 'ann'));
      time.elapse(const Duration(seconds: 6));
      expect(server.calls, ['/auth/refresh']);
      time.elapse(const Duration(seconds: 11));
      expect(server.calls, hasLength(2));
      expect(pending.waitsFor(_server), isTrue);

      server.down = false;
      online.add(null);
      time.elapse(const Duration(milliseconds: 100));
      expect(server.calls.last, '/auth/logout');
      expect(pending.waitsFor(_server), isFalse);

      server.calls.clear();
      time.elapse(const Duration(hours: 1));
      expect(server.calls, isEmpty);
    });
  });

  test('a server that only answers with errors is asked ever more rarely', () {
    server.refreshStatus = 503;
    run((time, pending) {
      unawaited(pending.record(_server, 'ann'));
      time.elapse(const Duration(days: 1));
      expect(server.calls.length, lessThan(30));
      expect(pending.waitsFor(_server), isTrue);
    });
  });

  for (final status in [429, 500, 503]) {
    test('a week of $status answers gives up nothing', () {
      server.refreshStatus = status;
      run((time, pending) {
        unawaited(pending.record(_server, 'ann'));
        time.elapse(const Duration(days: 9));
        expect(pending.waitsFor(_server), isTrue);
      });
    });
  }

  test('two refusals more than a week apart give up nothing', () {
    server.refreshStatus = 403;
    run((time, pending) {
      unawaited(pending.record(_server, 'ann'));
      time.elapse(const Duration(seconds: 7));
    });
    fakeAsync((time) {
      final pending = open()..start();
      time.elapse(const Duration(seconds: 1));
      expect(server.calls, hasLength(2));
      expect(pending.waitsFor(_server), isTrue);
      pending.dispose();
    }, initialTime: DateTime.now().add(const Duration(days: 8)));
  });

  test('and is given up on after a week of them, across launches', () {
    server.refreshStatus = 403;
    run((time, pending) {
      unawaited(pending.record(_server, 'ann'));
      time.elapse(const Duration(days: 4));
      expect(pending.waitsFor(_server), isTrue);
    });
    fakeAsync((time) {
      final pending = open();
      pending.start();
      time.elapse(const Duration(days: 4));
      expect(pending.waitsFor(_server), isFalse);
      server.calls.clear();
      time.elapse(const Duration(days: 1));
      expect(server.calls, isEmpty);
      pending.dispose();
    }, initialTime: DateTime.now().add(const Duration(days: 4)));
    expect(keys.read(pendingSignOutsHandle), completion(isNull));
  });

  test('being offline for longer than that gives up nothing', () {
    server.down = true;
    run((time, pending) {
      unawaited(pending.record(_server, 'ann'));
      time.elapse(const Duration(days: 9));
      expect(pending.waitsFor(_server), isTrue);
    });
  });

  test('a refresh refused for good, or with no cookie left, finishes it', () {
    for (final code in ['session_signed_out', 'session_cookie_missing']) {
      server
        ..calls.clear()
        ..refreshStatus = 401
        ..refusal = '{"error":"invalid credentials","code":"$code"}';
      run((time, pending) {
        unawaited(pending.record(_server, 'ann'));
        time.elapse(const Duration(seconds: 6));
        expect(server.calls, ['/auth/refresh']);
        expect(pending.waitsFor(_server), isFalse, reason: code);
      });
    }
  });

  test('a 401 that may not be from the server does not finish it', () {
    for (final refusal in [
      server.refusal,
      '{"error":"invalid credentials","code":"session_unknown"}',
    ]) {
      server
        ..refreshStatus = 401
        ..refusal = refusal;
      run((time, pending) {
        unawaited(pending.record(_server, 'ann'));
        time.elapse(const Duration(seconds: 6));
        expect(pending.waitsFor(_server), isTrue);

        server.refreshStatus = 200;
        time.elapse(const Duration(minutes: 1));
        expect(server.calls.last, '/auth/logout');
        expect(pending.waitsFor(_server), isFalse);
      });
    }
  });

  test('somebody who signed in again is not signed out', () {
    run((time, pending) {
      unawaited(pending.record(_server, 'ann'));
      time.flushMicrotasks();
      pending.signedIn(_server, 'bea');
      time.flushMicrotasks();
      expect(pending.waitsFor(_server), isTrue, reason: 'someone else');
      pending.signedIn(_server, 'ann');
      time.elapse(const Duration(minutes: 1));
      expect(server.calls, isEmpty);
    });
  });

  test('nor when another tab signed them in', () {
    run((time, pending) {
      unawaited(pending.record(_server, 'ann'));
      unawaited(
        keys.put(
          sessionHandleFor('https://space.example'),
          '{"user_id":"ann"}',
        ),
      );
      time.elapse(const Duration(seconds: 6));
      expect(server.calls, isEmpty);
      expect(pending.waitsFor(_server), isFalse);
    });
  });

  test('nor when they come back while a retry is running', () {
    run((time, pending) {
      server.holdRefresh = Completer();
      unawaited(pending.record(_server, 'ann'));
      time.elapse(const Duration(seconds: 6));
      expect(server.calls, ['/auth/refresh']);
      pending.signedIn(_server, 'ann');
      time.flushMicrotasks();
      server.holdRefresh!.complete();
      time.elapse(const Duration(seconds: 1));
      expect(server.calls, ['/auth/refresh']);
    });
  });

  test('nor when another tab signs them in while this one retries', () {
    run((time, otherTab) {
      server.holdRefresh = Completer();
      unawaited(otherTab.record(_server, 'ann'));
      time.elapse(const Duration(seconds: 6));
      expect(server.calls, ['/auth/refresh']);

      final signingIn = open();
      unawaited(
        keys.put(
          sessionHandleFor('https://space.example'),
          '{"user_id":"ann"}',
        ),
      );
      signingIn.signedIn(_server, 'ann');
      time.flushMicrotasks();
      server.holdRefresh!.complete();
      time.elapse(const Duration(seconds: 1));
      expect(server.calls, ['/auth/refresh']);
      expect(otherTab.waitsFor(_server), isFalse);
      signingIn.dispose();
    });
  });

  test('a sign-in waits for a running retry, and none starts under it', () {
    run((time, pending) {
      server.holdRefresh = Completer();
      unawaited(pending.record(_server, 'ann'));
      time.elapse(const Duration(seconds: 6));
      var clear = false;
      unawaited(pending.standAside().then((_) => clear = true));
      time.flushMicrotasks();
      expect(clear, isFalse);
      server
        ..refreshStatus = 503
        ..holdRefresh!.complete();
      time.elapse(const Duration(seconds: 1));
      expect(clear, isTrue);

      server.calls.clear();
      time.elapse(const Duration(seconds: 50));
      online.add(null);
      time.flushMicrotasks();
      expect(server.calls, isEmpty);
      time.elapse(const Duration(minutes: 2));
      expect(server.calls, isNotEmpty);
    });
  });

  testWidgets('the sign-in screen says so until it is finished', (
    tester,
  ) async {
    final pending = open();
    addTearDown(pending.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyStoreProvider.overrideWithValue(keys),
          serverUrlProvider.overrideWithValue(_server),
          pendingSignOutsProvider.overrideWithValue(pending),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: SignInReasonNotices()),
        ),
      ),
    );
    final notice = find.textContaining('sign-out is not finished');
    expect(notice, findsNothing);

    await pending.record(_server, 'ann');
    await tester.pump();
    expect(notice, findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(server.calls, ['/auth/refresh', '/auth/logout']);
    expect(notice, findsNothing);
  });
}
