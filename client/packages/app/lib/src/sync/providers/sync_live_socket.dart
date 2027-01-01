// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one live socket of a sync session: connecting it, holding and applying
/// what it delivers, broadcasting it, and closing it.
library;

import 'dart:async';

import 'package:slimm_api/api.dart';

import 'sync_frame_queue.dart';

class SyncLiveSocket {
  /// The open connection, null while the socket is down.
  EventConnection? get connection => _connection;
  EventConnection? _connection;
  StreamSubscription<ServerEvent>? _events;
  SerialFrameQueue? _frames;

  /// Every event this session receives, broadcast to features (presence, typing, reactions, pins, polls) that need no socket of their own.
  /// Outlives any one connection: never recreated by [close] or a reconnect.
  final _liveEvents = StreamController<ServerEvent>.broadcast();
  Stream<ServerEvent> get liveEvents => _liveEvents.stream;

  final _watchedCanvases = <String>[];

  /// Tells the server a canvas is open here so it sends its live frames; call the result when it closes.
  void Function() watchCanvas(String channelId) {
    _watchedCanvases.add(channelId);
    _connection?.canvasWatch(_watchedCanvases.toSet());
    return () {
      _watchedCanvases.remove(channelId);
      _connection?.canvasWatch(_watchedCanvases.toSet());
    };
  }

  /// Attaches the socket and returns the queue its frames land in, held until
  /// the caller flushes it. Null when [isCurrent] turned false meanwhile.
  ///
  /// [isCurrent] is checked after the ticket mint and the connect, both
  /// network round trips a stop can land inside (docs/internals.md, sync generations).
  Future<SerialFrameQueue?> attach(
    SlimmApi api, {
    required bool Function() isCurrent,
    required bool? Function() active,
    required bool Function() elsewhere,
    required Future<void> Function(ServerEvent event) apply,
    required void Function() onDropped,
  }) async {
    final ticket = await api.webSocketTicket();
    if (!isCurrent()) return null;
    await api.awaitTrust();
    if (!isCurrent()) return null;
    final connection = await EventConnection.connect(
      url: api.webSocketUrl,
      ticket: ticket.ticket,
      open: api.openWebSocket,
      active: active(),
      elsewhere: elsewhere(),
    );
    if (!isCurrent()) {
      await connection.close();
      return null;
    }
    _connection = connection;
    connection.canvasWatch(_watchedCanvases.toSet());

    final frames = SerialFrameQueue(
      apply,
      onError: (_, _) {
        if (isCurrent()) onDropped();
      },
    );
    _frames = frames;
    void lost() {
      frames.closed = true;
      onDropped();
    }

    _events = connection.events.listen(
      (event) {
        if (!isCurrent()) return;

        // Broadcast first and unconditionally, so no listener depends on the applier knowing its event type.
        _liveEvents.add(event);
        frames.add(event);
      },
      onError: (_) => lost(),
      onDone: lost,
    );
    return frames;
  }

  /// Completes once every frame this socket has delivered so far is in the
  /// store, so a reader can tell a channel still arriving from one that never will.
  Future<void> framesApplied() => _frames?.applied() ?? Future.value();

  /// Drops the current connection and whatever it still held.
  Future<void> close() async {
    await _events?.cancel();
    _events = null;
    _frames?.clear();
    _frames = null;
    final connection = _connection;
    _connection = null;
    try {
      await connection?.close();
    } on Object catch (error, stack) {
      // An uncaught throw here would end start() before its retry is scheduled, leaving the client offline for good.
      AppLog.swallowed(
        LogTag.sync,
        'Closing the old socket failed',
        error,
        stack,
      );
    }
  }

  void dispose() {
    unawaited(close());
    unawaited(_liveEvents.close());
  }
}
