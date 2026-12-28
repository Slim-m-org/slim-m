// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The signalling dial does not wait out TCP's pauses, and ends when it is given up.
library;

import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/signal_dial_io.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

/// One TCP connect to a network that says nothing until told to.
class _Connect {
  final socket = Completer<Socket>();
  var cancelled = false;

  ConnectionTask<Socket> get task =>
      ConnectionTask.fromSocket(socket.future, () => cancelled = true);
}

class _Socket implements Socket {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('a network that comes back is met by the next connect, not by the first',
      () {
    fakeAsync((time) {
      final tries = <_Connect>[];
      final race = TcpRace(
        'h',
        443,
        persistent: true,
        start: (_, __) async {
          tries.add(_Connect());
          return tries.last.task;
        },
      );
      Socket? got;
      race.first.then((socket) => got = socket);

      time.elapse(const Duration(seconds: 4));
      expect(tries, hasLength(3));
      final back = _Socket();
      tries.last.socket.complete(back);
      time.flushMicrotasks();

      expect(got, same(back));
      expect(tries.map((t) => t.cancelled), [true, true, false]);
      time.elapse(const Duration(seconds: 10));
      expect(tries, hasLength(3));
    });
  });

  test('a refusal ends any dial at once', () {
    fakeAsync((time) {
      for (final code in const [111, 61, 10061, 1225]) {
        Object? ended;
        TcpRace(
          'h',
          443,
          persistent: true,
          start: (_, __) => Future.error(
            SocketException('refused', osError: OSError('', code)),
          ),
        ).first.then<void>((_) {}, onError: (Object e) => ended = e);
        time.flushMicrotasks();
        expect(ended, isA<SocketException>());
      }
      expect(time.pendingTimers, isEmpty);
    });
  });

  test(
      'no way to the host ends a first join at once, and a lost call tries '
      'again', () {
    fakeAsync((time) {
      Future<ConnectionTask<Socket>> unreachable(String host, int port) =>
          Future.error(
            const SocketException('', osError: OSError('unreachable', 101)),
          );
      Object? first;
      TcpRace('h', 443, persistent: false, start: unreachable)
          .first
          .then<void>((_) {}, onError: (Object e) => first = e);
      Object? again;
      final lost = TcpRace('h', 443, persistent: true, start: unreachable);
      lost.first.then<void>((_) {}, onError: (Object e) => again = e);

      time.elapse(const Duration(seconds: 9));
      expect(first, isA<SocketException>());
      expect(again, isNull);
      lost.cancel();
      time.flushMicrotasks();
      expect(again, isA<SocketException>());
      expect(time.pendingTimers, isEmpty);
    });
  });

  test('a link without a port dials the one its scheme stands for', () async {
    final dialled = <(String, int)>[];
    for (final url in [
      'wss://calls.example.com/rtc',
      'ws://10.0.0.2:7880/rtc'
    ]) {
      await expectLater(
        dialSignalSocket(
          Uri.parse(url),
          null,
          abandoned: Completer<void>().future,
          persistent: false,
          start: (host, port) {
            dialled.add((host, port));
            throw const SocketException('not in a test');
          },
        ),
        throwsA(isA<SocketException>()),
      );
    }
    expect(dialled, [('calls.example.com', 443), ('10.0.0.2', 7880)]);
  });

  test('a dial given up while the server is silent leaves no connection open',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final ended = Completer<void>();
    var asked = false;
    server.listen(
      (socket) => socket.listen(
        (_) => asked = true,
        onDone: ended.complete,
        onError: (_) {},
      ),
    );
    final abandoned = Completer<void>();
    final failed = expectLater(
      dialSignalSocket(
        Uri.parse('ws://127.0.0.1:${server.port}/rtc'),
        null,
        abandoned: abandoned.future,
        persistent: true,
      ),
      throwsA(anything),
    );
    await pollUntil(() => asked);
    abandoned.complete();
    await failed;
    await ended.future;
  });
}
