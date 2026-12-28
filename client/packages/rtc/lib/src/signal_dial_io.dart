// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A WebSocket dial that ends when it is given up, and does not wait out TCP's own pauses.
///
/// On a dead network TCP waits 1, 2, 4, 8 and 16 s between its tries, so a dial begun
/// during a loss came back long after the network did (see docs/voice-health.md).
library;

import 'dart:async';
import 'dart:io';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'host_reach_io.dart' show hostPort;

/// How often a dial tries a new TCP connect beside the ones still waiting.
const kRedialEvery = Duration(milliseconds: 1500);

/// Opens [url], or ends with nothing left running once [abandoned] completes.
///
/// A [persistent] dial tries again while the network is unreachable, for a call that was up.
/// A refusal is an answer and ends it, so that LiveKit goes on at its own pace.
Future<WebSocketChannel?> dialSignalSocket(
  Uri url,
  Map<String, String>? headers, {
  required Future<void> abandoned,
  required bool persistent,
  TcpStart start = Socket.startConnect,
}) async {
  final client = HttpClient();
  client.connectionFactory = (target, proxyHost, proxyPort) async {
    final direct = proxyHost == null;
    final tcp = TcpRace(
      proxyHost ?? target.host,
      // Dart names port 0 in [target] when [url] leaves its port out.
      proxyPort ?? hostPort(url),
      persistent: persistent,
      start: start,
    );
    unawaited(abandoned.then((_) => tcp.cancel()));
    final socket = direct && target.isScheme('https')
        ? tcp.first.then<Socket>(
            (socket) => SecureSocket.secure(socket, host: target.host),
          )
        : tcp.first;
    // It can fail before the client gets to listen, and the client still hears it.
    socket.ignore();
    return ConnectionTask.fromSocket(socket, tcp.cancel);
  };
  unawaited(abandoned.then((_) => client.close(force: true)));
  try {
    return IOWebSocketChannel(
      await WebSocket.connect(
        url.toString(),
        headers: headers,
        customClient: client,
      ),
    );
  } finally {
    client.close();
  }
}

/// Starts one TCP connect.
typedef TcpStart = Future<ConnectionTask<Socket>> Function(
  String host,
  int port,
);

/// ECONNREFUSED on Linux and Android, on macOS and iOS, and Windows' two numbers for it.
bool _refused(Object error) =>
    error is SocketException &&
    const {111, 61, 10061, 1225}.contains(error.osError?.errorCode);

/// Several TCP connects to one address, a new one every [kRedialEvery]; the first to answer is kept and the rest are dropped.
class TcpRace {
  TcpRace(
    this.host,
    this.port, {
    required this.persistent,
    TcpStart start = Socket.startConnect,
  }) : _start = start {
    // A dial given up early has nobody left to hear that it failed.
    _won.future.ignore();
    _try();
  }

  final String host;
  final int port;
  final bool persistent;
  final TcpStart _start;
  final _won = Completer<Socket>();
  final _running = <ConnectionTask<Socket>>[];
  int _starting = 0;
  Timer? _next;

  Future<Socket> get first => _won.future;

  Future<void> _try() async {
    _next = Timer(kRedialEvery, _try);
    _starting++;
    ConnectionTask<Socket>? task;
    try {
      task = await _start(host, port);
      _running.add(task);
      if (_won.isCompleted) task.cancel();
      final socket = await task.socket;
      if (_won.isCompleted) return socket.destroy();
      _won.complete(socket);
      _running.remove(task);
      _stop();
    } on Object catch (error, stack) {
      _running.remove(task);
      if (_won.isCompleted) return;
      if (!_refused(error) && (persistent || _starting > 1)) return;
      _won.completeError(error, stack);
      _stop();
    } finally {
      _starting--;
    }
  }

  void cancel() {
    if (_won.isCompleted) return;
    _won.completeError(const SocketException('The dial was given up'));
    _stop();
  }

  void _stop() {
    _next?.cancel();
    for (final task in [..._running]) {
      task.cancel();
    }
  }
}
