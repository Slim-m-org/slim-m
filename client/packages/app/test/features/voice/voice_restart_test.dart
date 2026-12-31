// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the app answers when the call's engine wants to join again from the start.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_rejoin.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

const _json = {'content-type': 'application/json'};

/// Every token request after the join gets [later]; the join itself is always granted.
class _Server {
  Future<http.Response> Function(int ask) later = (ask) async =>
      _token('fresh');
  final asked = <Map<String, String>>[];
  var _tokens = 0;

  late final client = MockClient((request) async {
    final notice = noticeNotOwed(request);
    if (notice != null) return notice;
    if (request.url.path.endsWith('/voice/heartbeat')) {
      return http.Response('', 204);
    }
    if (!request.url.path.endsWith('/voice/token')) {
      return http.Response('{}', 404);
    }
    if (_tokens++ == 0) return _token('first');
    asked.add(request.url.queryParameters);
    return later(asked.length);
  });
}

http.Response _token(String jwt, {String room = 'r', bool checked = true}) =>
    http.Response(
      jsonEncode({
        'url': 'wss://sfu.example.com',
        'room': room,
        'token': jwt,
        'expires_at': 0,
        'can_publish': true,
        if (checked && jwt != 'first') 'comeback_checked': true,
      }),
      200,
      headers: _json,
    );

http.Response _elsewhere() => http.Response(
  '{"error":"on a call elsewhere","code":"on_call_elsewhere"}',
  409,
  headers: _json,
);

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  late _Server server;
  late FakeSession session;
  late VoiceController controller;

  Future<AskBeforeRestart> joined() async {
    server = _Server();
    session = FakeSession();
    controller = harness.controllerWith(session, server.client);
    await controller.join('general');
    return session.returns.ask!;
  }

  test('a call still this device\'s is joined with the fresh token', () async {
    final ask = await joined();

    expect(await ask('first'), 'fresh');
    expect(server.asked.single['automatic'], 'true');
  });

  test('a call taken elsewhere is stayed out of, for good', () async {
    final ask = await joined();
    server.later = (_) async => _elsewhere();

    expect(await ask('first'), isNull);
    session.dropWith(VoiceDisconnect.connectionLost);
    await pumpEventQueue();

    expect(controller.state.error, VoiceRejoin.onCallElsewhere);
    expect(controller.state.endedElsewhere, isTrue);
    expect(controller.state.rejoining, isFalse);
  });

  test('somebody ejected stays out and is told why', () async {
    final ask = await joined();
    server.later = (_) async => http.Response(
      '{"error":"removed","code":"removed_from_call"}',
      409,
      headers: _json,
    );

    expect(await ask('first'), isNull);
    session.dropWith(VoiceDisconnect.connectionLost);
    await pumpEventQueue();

    expect(controller.state.error, 'You were removed from this call.');
    expect(controller.state.rejoining, isFalse);
  });

  test('a call that ended unheard is stayed out of and named so', () async {
    final ask = await joined();
    server.later = (_) async => http.Response(
      '{"error":"this call has ended","code":"call_ended"}',
      409,
      headers: _json,
    );

    expect(await ask('first'), isNull);
    session.dropWith(VoiceDisconnect.connectionLost);
    await pumpEventQueue();

    expect(controller.state.error, 'This call has ended.');
    expect(controller.state.rejoining, isFalse);
  });

  test('no answer is thrown, and a later one is used', () async {
    final ask = await joined();
    server.later = (n) async => n == 1 ? http.Response('', 503) : _token('two');

    await expectLater(ask('first'), throwsA(anything));
    expect(await ask('first'), 'two');
  });

  test('a hang-up while the question is out stays out', () async {
    final ask = await joined();
    final answer = Completer<http.Response>();
    server.later = (_) => answer.future;

    final asking = ask('first');
    await pumpEventQueue();
    await controller.leave();
    answer.complete(_token('fresh'));

    expect(await asking, isNull);
  });

  test(
    'another room ends this connection for the app to join afresh',
    () async {
      final ask = await joined();
      server.later = (_) async => _token('fresh', room: 'other');

      expect(await ask('first'), isNull);
      expect(controller.serverWord.movedAway('general'), isFalse);
    },
  );

  test('a server too old to check leaves the token as it was', () async {
    final ask = await joined();
    server.later = (_) async => _token('fresh', checked: false);

    expect(await ask('first'), 'first');
  });

  test('a proxy in front of a restarting server has no say', () async {
    final ask = await joined();
    server.later = (n) async => switch (n) {
      1 => http.Response('<html>', 404),
      2 => http.Response('<html>', 403),
      _ => _token('fresh'),
    };

    await expectLater(ask('first'), throwsA(anything));
    await expectLater(ask('first'), throwsA(anything));
    expect(await ask('first'), 'fresh');
  });

  test('a refusal of the server itself ends the call', () async {
    final ask = await joined();
    server.later = (_) async =>
        http.Response('{"error":"forbidden"}', 403, headers: _json);

    expect(await ask('first'), isNull);
  });
}
