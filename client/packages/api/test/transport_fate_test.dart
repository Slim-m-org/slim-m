// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a failed request is said to have done: only one that never left may
/// promise that nothing changed.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

SlimmApi _api(Object failure, {Object? then}) {
  var calls = 0;
  return SlimmApi(
    baseUrl: Uri.parse('https://slim.test'),
    session: SessionStore(
      tokens: const TokenPair(
        userId: 'user-1',
        accessToken: 'access',
        refreshToken: 'refresh',
        accessExpiresAt: 4102444800000,
      ),
    ),
    httpClient: MockClient((request) async {
      calls++;
      throw calls > 1 && then != null ? then : failure;
    }),
  );
}

Future<RequestFate> _fate(Future<Object?> Function() request) async {
  try {
    await request();
  } on TransportException catch (e) {
    return e.fate;
  }
  fail('the request was expected to fail');
}

void main() {
  const refused = SocketException('Connection refused');

  test('a write that never connected changed nothing', () async {
    for (final failure in [
      refused,
      const SocketException('Failed host lookup: slim.test'),
      const HandshakeException('bad certificate'),
    ]) {
      expect(
        await _fate(_api(failure).webSocketTicket),
        RequestFate.neverSent,
        reason: '$failure',
      );
    }
  });

  test('a write that got no answer may have been carried out', () async {
    for (final failure in [
      TimeoutException('slow'),
      const SocketException('Connection reset by peer'),
      http.ClientException('Connection closed before full header was received'),
    ]) {
      expect(
        await _fate(_api(failure).webSocketTicket),
        RequestFate.maybeApplied,
        reason: '$failure',
      );
    }
  });

  test('a read never says anything about changes', () async {
    expect(await _fate(_api(refused).listChannels), RequestFate.readOnly);
  });

  test('a repeat that never connected does not clear the first attempt',
      () async {
    final api = _api(
      http.ClientException('Connection closed'),
      then: refused,
    );
    expect(
      await _fate(() => api.deleteChannel('c')),
      RequestFate.maybeApplied,
    );
  });

  test('a replay told to sign in again does not clear the first attempt',
      () async {
    for (final refresh in [true, false]) {
      var deletes = 0;
      final api = SlimmApi(
        baseUrl: Uri.parse('https://slim.test'),
        session: SessionStore(
          tokens: const TokenPair(
            userId: 'user-1',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 4102444800000,
          ),
        ),
        httpClient: MockClient((request) async {
          if (request.url.path == '/auth/refresh') {
            // Either the rotation never connects, or it works and the next send does not.
            if (!refresh) throw refused;
            return http.Response(
              '{"user_id":"user-1","access_token":"new",'
              '"refresh_token":"new","access_expires_at":4102444800000}',
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          deletes++;
          if (deletes == 1) {
            throw http.ClientException('Connection closed');
          }
          if (deletes == 2) return http.Response('', 401);
          throw refused;
        }),
      );
      expect(
        await _fate(() => api.deleteChannel('c')),
        RequestFate.maybeApplied,
        reason: 'rotation succeeds: $refresh',
      );
    }
  });
}
