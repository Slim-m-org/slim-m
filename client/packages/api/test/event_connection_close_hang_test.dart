// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A browser socket that lost its network never finishes closing; the reconnect must not wait on it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _HungSink implements WebSocketSink {
  _HungSink(this.onFrame);
  final void Function(String frame) onFrame;
  final closeRequested = Completer<void>();

  @override
  void add(Object? data) => onFrame(data! as String);
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream<dynamic> stream) async {}
  @override
  Future<void> close([int? closeCode, String? closeReason]) {
    if (!closeRequested.isCompleted) closeRequested.complete();
    return Completer<void>().future;
  }

  @override
  Future<void> get done => Completer<void>().future;
}

class _HungChannel implements WebSocketChannel {
  _HungChannel({required this.answersHello}) {
    sink = _HungSink((frame) {
      if (answersHello && (jsonDecode(frame) as Map)['type'] == 'hello') {
        _frames.add(jsonEncode({'type': 'hello', 'protocol': protocolVersion}));
      }
    });
  }
  final bool answersHello;
  final _frames = StreamController<dynamic>();
  @override
  late final _HungSink sink;
  @override
  Stream<dynamic> get stream => _frames.stream;
  @override
  Future<void> get ready => Future.value();
  @override
  String? get protocol => null;
  @override
  int? get closeCode => null;
  @override
  String? get closeReason => null;

  // The channel combinators are never used by the connection under test.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('closing a connection whose socket never finishes closing still returns',
      () async {
    final channel = _HungChannel(answersHello: true);
    final connection = await EventConnection.connect(
      url: Uri.parse('wss://slim.test/ws'),
      ticket: 't',
      open: (_) => channel,
    );
    await connection.close().timeout(
          const Duration(seconds: 6),
          onTimeout: () => fail('close waited on the dead socket'),
        );
    expect(channel.sink.closeRequested.isCompleted, isTrue);
  });

  test(
      'a handshake that times out is refused even if the socket will not close',
      () async {
    final channel = _HungChannel(answersHello: false);
    await expectLater(
      EventConnection.connect(
        url: Uri.parse('wss://slim.test/ws'),
        ticket: 't',
        timeout: const Duration(milliseconds: 100),
        open: (_) => channel,
      ).timeout(const Duration(seconds: 6)),
      throwsA(isA<EventConnectionRefused>()),
    );
  });
}
