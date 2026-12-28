// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A failed repair must not wait on LiveKit's own check of a dead network.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/src/signal_route.dart';
import 'package:web_socket_channel/io.dart';

/// Clients whose connect never answers, as on a dead network.
class _DeadNetwork extends HttpOverrides {
  final limits = <Duration?>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (_, __, ___) async {
      limits.add(client.connectionTimeout);
      return ConnectionTask.fromSocket(Completer<Socket>().future, () {});
    };
    return client;
  }
}

void main() {
  test('the check after a failed repair ends soon', () async {
    final network = _DeadNetwork();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.transform(WebSocketTransformer()).listen((socket) {});
    addTearDown(() => server.close(force: true));
    final live = HttpClient();
    var up = true;
    await HttpOverrides.runWithHttpOverrides(() async {
      final client = SignalRoute(
        (_, __) async => null,
        dial: (_, __, {required abandoned, required persistent}) async => up
            ? IOWebSocketChannel(await WebSocket.connect(
                'ws://127.0.0.1:${server.port}',
                customClient: live,
              ))
            : throw const SocketException('dead'),
      ).client();
      Future<void> connect() => client.connect(
            'wss://calls.example.com',
            'token',
            connectOptions: const lk.ConnectOptions(),
            roomOptions: const lk.RoomOptions(),
          );
      await connect();
      up = false;
      final began = Stopwatch()..start();
      await expectLater(connect(), throwsA(anything));
      expect(began.elapsed, lessThan(const Duration(seconds: 4)));
      expect(network.limits, [kRepairCheckLimit]);
    }, network);
  });
}
