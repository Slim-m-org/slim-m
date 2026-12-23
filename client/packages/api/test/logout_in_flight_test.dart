// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A logout still waiting for its answer can be given up on, and is not cut off by closing the client.
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

class _Held extends http.BaseClient {
  final sent = <http.BaseRequest>[];
  final answer = Completer<int>();
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sent.add(request);
    return http.StreamedResponse(const Stream.empty(), await answer.future);
  }

  @override
  void close() => closed = true;
}

SlimmApi _client(_Held held) => SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: held,
    );

void main() {
  test('closing waits for a logout under way', () async {
    for (final status in [204, 500]) {
      final held = _Held();
      final api = _client(held);
      final done = api.logout().then<void>((_) {}, onError: (_) {});
      await Future<void>.delayed(Duration.zero);

      api.close();
      expect(held.closed, isFalse);
      held.answer.complete(status);
      await done;
      await Future<void>.delayed(Duration.zero);

      expect(held.closed, isTrue);
    }
  });

  test('closing with no logout under way closes at once', () {
    final held = _Held();
    _client(held).close();
    expect(held.closed, isTrue);
  });

  test('a logout carries the trigger that gives it up', () async {
    final held = _Held();
    final giveUp = Completer<void>();
    unawaited(_client(held).logout(abort: giveUp.future));
    await Future<void>.delayed(Duration.zero);

    final request = held.sent.single;
    expect((request as http.Abortable).abortTrigger, same(giveUp.future));
    held.answer.complete(204);
  });

  for (final givenUp in [true, false]) {
    test('over a real socket with the client closed, given up on: $givenUp',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final received = Completer<HttpRequest>();
      server.listen(received.complete);
      final api = SlimmApi(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        session: SessionStore(
          tokens: const TokenPair(
            userId: 'u',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      );
      final giveUp = Completer<void>();
      Object? error;
      final done = api
          .logout(abort: giveUp.future)
          .then<void>((_) {}, onError: (Object e) => error = e);
      api.close();
      final request = await received.future;
      expect(request.uri.path, '/auth/logout');

      if (givenUp) {
        giveUp.complete();
      } else {
        request.response.statusCode = 204;
        await request.response.close();
      }
      await done;

      expect(error, givenUp ? isA<TransportException>() : isNull);
    });
  }
}
