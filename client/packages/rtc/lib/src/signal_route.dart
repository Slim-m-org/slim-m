// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call's signalling socket, opened over the server's own network when the app offers a way there.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/core/signal_client.dart' as lk_signal;
// ignore: implementation_imports
import 'package:livekit_client/src/proto/livekit_models.pb.dart' as lk_models;
// ignore: implementation_imports
import 'package:livekit_client/src/support/websocket.dart' as lk_ws;
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:web_socket_channel/web_socket_channel.dart';

import 'signal_check_limit.dart';
import 'signal_dial.dart';

/// Opens the call's signalling socket another way than LiveKit would; null leaves it to LiveKit.
typedef SignalSocketOpen = Future<WebSocketChannel?> Function(
  Uri url,
  Map<String, String>? headers,
);

/// Dials the public way until [abandoned]; null where only LiveKit can.
typedef SignalDial = Future<WebSocketChannel?> Function(
  Uri url,
  Map<String, String>? headers, {
  required Future<void> abandoned,
  required bool persistent,
});

/// Every signalling connect of a session's calls, first through [SignalSocketOpen].
///
/// LiveKit gives a dial up after a while but leaves it running. Finished late,
/// it told the server to resume a call that had been restarted meanwhile, and
/// that tore the restarted call down again.
class SignalRoute {
  SignalRoute(
    this._open, {
    SignalDial dial = dialSignalSocket,
    this.dialLimit = const Duration(seconds: 10),
  }) : _dial = dial;

  final SignalSocketOpen _open;
  final SignalDial _dial;

  /// LiveKit's own limit, `Timeouts.connection`, which the call leaves at its default.
  final Duration dialLimit;
  bool _direct = false;
  bool _wasUp = false;
  _Attempt? _attempt;

  /// Whether the socket opened last came from [SignalSocketOpen] rather than LiveKit.
  bool get direct => _direct;

  /// The signal client for one room's engine.
  lk_signal.SignalClient client() {
    _wasUp = false;
    return RoutedSignalClient._(this, Zone.current);
  }

  /// The [lk_ws.WebSocketConnector] a signal client dials with.
  Future<lk_ws.LiveKitWebSocket> connect(
    Uri uri, {
    lk_ws.WebSocketEventHandlers? options,
    Map<String, String>? headers,
    lk.NetworkOptions? networkOptions,
  }) =>
      _run(uri, headers, _Attempt(options));

  Future<lk_ws.LiveKitWebSocket> _run(
    Uri uri,
    Map<String, String>? headers,
    _Attempt attempt,
  ) async {
    _attempt?.giveUp();
    _attempt = attempt;
    try {
      final socket = await _connect(uri, headers, attempt).timeout(dialLimit);
      attempt.landed = true;
      _wasUp = true;
      return socket;
    } on Object {
      attempt.giveUp();
      rethrow;
    } finally {
      if (identical(_attempt, attempt)) _attempt = null;
    }
  }

  Future<lk_ws.LiveKitWebSocket> _connect(
    Uri uri,
    Map<String, String>? headers,
    _Attempt attempt,
  ) async {
    final own = await _tryOpen(uri, headers);
    if (!attempt.givenUp) _direct = own != null;
    final channel = own ??
        (attempt.givenUp ? null : await _dialPublic(uri, headers, attempt));
    if (attempt.givenUp) {
      unawaited(channel?.sink.close());
      throw TimeoutException('The signalling dial was given up');
    }
    if (channel != null) return _ChannelSocket(channel, attempt.handlers);
    final socket = await lk_ws.LiveKitWebSocket.connect(
      uri,
      options: attempt.handlers,
      headers: headers,
    );
    if (attempt.givenUp) unawaited(socket.dispose());
    return socket;
  }

  /// Fails the way LiveKit's own socket does, which decides how it retries.
  Future<WebSocketChannel?> _dialPublic(
    Uri uri,
    Map<String, String>? headers,
    _Attempt attempt,
  ) async {
    try {
      return await _dial(
        uri,
        headers,
        abandoned: attempt.whenGivenUp,
        persistent: _wasUp,
      );
    } on Object catch (error) {
      throw lk_ws.WebSocketException('Failed to connect', error);
    }
  }

  Future<WebSocketChannel?> _tryOpen(
    Uri uri,
    Map<String, String>? headers,
  ) async {
    try {
      return await _open(uri, headers);
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'The other way to the call signalling failed; LiveKit connects',
        error,
        stack,
      );
      return null;
    }
  }
}

/// How long a repair lets LiveKit ask the server why a dial failed.
const kRepairCheckLimit = Duration(milliseconds: 1500);

/// One room's signal client, which can call its own dial off.
///
/// LiveKit asks the server why a dial failed, over a connect without any limit:
/// begun during a loss, it held the repair for seconds after the network was back.
class RoutedSignalClient extends lk_signal.SignalClient {
  RoutedSignalClient._(SignalRoute route, Zone outside)
      : this._on(route, outside, _Dial());

  RoutedSignalClient._on(SignalRoute route, Zone outside, _Dial dial)
      : _route = route,
        super(
          // Outside the limit below, which is for LiveKit's own request only.
          (uri, {options, headers, networkOptions}) => outside.run(
            () => route._run(uri, headers, dial.attempt = _Attempt(options)),
          ),
        ) {
    _dial = dial;
  }

  final SignalRoute _route;
  late final _Dial _dial;

  /// Ends the dial still running, so that none lands after the person hung up.
  void endDial() => _dial.attempt?.giveUp();

  @override
  Future<void> connect(
    String uriString,
    String token, {
    required lk.ConnectOptions connectOptions,
    required lk.RoomOptions roomOptions,
    bool reconnect = false,
    lk_models.ReconnectReason? reconnectReason,
  }) =>
      withConnectLimit(
        _route._wasUp ? kRepairCheckLimit : _route.dialLimit,
        () => super.connect(
          uriString,
          token,
          connectOptions: connectOptions,
          roomOptions: roomOptions,
          reconnect: reconnect,
          reconnectReason: reconnectReason,
        ),
      );
}

/// The attempt a client started last.
class _Dial {
  _Attempt? attempt;
}

/// One dial, whose socket stays unheard once LiveKit has gone on without it.
class _Attempt {
  _Attempt(this._handlers);

  final lk_ws.WebSocketEventHandlers? _handlers;
  final _givenUp = Completer<void>();

  /// Set once its socket is LiveKit's, which closes it itself.
  bool landed = false;

  bool get givenUp => _givenUp.isCompleted;
  Future<void> get whenGivenUp => _givenUp.future;

  void giveUp() {
    if (!givenUp && !landed) _givenUp.complete();
  }

  late final handlers = lk_ws.WebSocketEventHandlers(
    onData: (data) => givenUp ? null : _handlers?.onData?.call(data),
    onError: (error) => givenUp ? null : _handlers?.onError?.call(error),
    onDispose: () => givenUp ? null : _handlers?.onDispose?.call(),
  );
}

/// LiveKit's socket over a [WebSocketChannel], behaving as LiveKit's own dart:io one does.
class _ChannelSocket extends lk_ws.LiveKitWebSocket {
  _ChannelSocket(this._channel, this._handlers) {
    _subscription = _channel.stream.listen(
      (data) {
        if (!isDisposed) _handlers?.onData?.call(data);
      },
      onError: (Object error) => _handlers?.onError?.call(error),
      onDone: () async {
        _open = false;
        await _subscription.cancel();
        _handlers?.onDispose?.call();
      },
    );
    onDispose(() async {
      if (!_open) return;
      _open = false;
      await _channel.sink.close();
    });
  }

  final WebSocketChannel _channel;
  final lk_ws.WebSocketEventHandlers? _handlers;
  late final StreamSubscription<dynamic> _subscription;
  bool _open = true;

  @override
  void send(List<int> data) {
    if (!_open) return;
    try {
      _channel.sink.add(data);
    } on StateError catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'The call signalling closed under a send; LiveKit reconnects',
        error,
        stack,
      );
    }
  }
}
