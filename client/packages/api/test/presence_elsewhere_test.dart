// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Another Space is on my screen": what the hello and a viewing report say
/// about oneself, and what a frame and a batch lookup say about others.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late StreamIterator<Map<String, dynamic>> frames;

  setUp(() async {
    final received = StreamController<Map<String, dynamic>>();
    frames = StreamIterator(received.stream);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        received.add(frame);
        if (frame['type'] == 'hello') {
          socket
              .add(jsonEncode({'type': 'hello', 'protocol': protocolVersion}));
        }
      });
    });
  });

  tearDown(() => server.close(force: true));

  Future<EventConnection> open({bool elsewhere = false}) =>
      EventConnection.connect(
        url: Uri.parse('ws://127.0.0.1:${server.port}/ws'),
        ticket: 't',
        timeout: const Duration(seconds: 2),
        elsewhere: elsewhere,
      );

  Future<Map<String, dynamic>> next() async {
    await frames.moveNext().timeout(const Duration(seconds: 2));
    return frames.current;
  }

  test('the hello and a report say so, and nothing at all when here', () async {
    final connection = await open(elsewhere: true);
    expect((await next())['elsewhere'], isTrue);
    connection.viewing(const [], elsewhere: true);
    expect(await next(), {
      'type': 'viewing',
      'channel_ids': <String>[],
      'elsewhere': true,
    });
    connection.viewing(const ['c1']);
    expect(await next(), {
      'type': 'viewing',
      'channel_ids': ['c1'],
    });
    await connection.close();
  });

  test('a hello from the Space on screen has no such key', () async {
    final connection = await open();
    expect((await next()).containsKey('elsewhere'), isFalse);
    await connection.close();
  });

  PresenceChanged frame(Map<String, Object?> extra) => ServerEvent.parse(
        jsonEncode({
          'type': 'presence.changed',
          'user_id': 'u1',
          'status': 'online',
          ...extra,
        }),
      )! as PresenceChanged;

  test('a frame says it, and an older server that does not reads as here', () {
    expect(frame({'elsewhere': true}).elsewhere, isTrue);
    expect(frame({}).elsewhere, isFalse);
  });

  test('a batch lookup says it the same way', () {
    PresenceStatus status(Map<String, Object?> extra) =>
        PresenceStatus.fromJson(
            {'user_id': 'u1', 'status': 'online', ...extra});
    expect(status({'elsewhere': true}).elsewhere, isTrue);
    expect(status({}).elsewhere, isFalse);
  });
}
