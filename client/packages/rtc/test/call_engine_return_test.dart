// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the call's engine asks before it joins the call again, and what it starts once the call was left.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/core/signal_client.dart' as lk_signal;
// ignore: implementation_imports
import 'package:livekit_client/src/core/transport.dart' as lk_transport;
// ignore: implementation_imports
import 'package:livekit_client/src/internal/events.dart' as lk_events;
// ignore: implementation_imports
import 'package:livekit_client/src/proto/livekit_models.pb.dart' as lk_models;
// ignore: implementation_imports
import 'package:livekit_client/src/types/internal.dart' as lk_internal;
import 'package:slimm_rtc/src/call_engine.dart';
import 'package:slimm_rtc/src/call_return.dart';

/// Records each token a dial used, then fails it, so a restart ends there.
class _Signal extends lk_signal.SignalClient {
  _Signal()
      : super((_, {options, headers, networkOptions}) async =>
            throw UnimplementedError());

  final dialled = <String>[];

  @override
  Future<void> connect(
    String uriString,
    String token, {
    required lk.ConnectOptions connectOptions,
    required lk.RoomOptions roomOptions,
    bool reconnect = false,
    lk_models.ReconnectReason? reconnectReason,
  }) async {
    dialled.add(token);
    throw lk.ConnectException('no server here',
        reason: lk.ConnectionErrorReason.InternalError);
  }
}

/// The peer connection the call's media runs over.
class _Media implements rtc.RTCPeerConnection {
  var state = rtc.RTCPeerConnectionState.RTCPeerConnectionStateConnected;
  var isClosed = false;

  @override
  Future<rtc.RTCPeerConnectionState?> getConnectionState() async => state;

  @override
  Future<rtc.RTCSignalingState?> getSignalingState() async =>
      rtc.RTCSignalingState.RTCSignalingStateStable;

  @override
  Future<List<rtc.RTCRtpSender>> getSenders() async => const [];

  @override
  Future<void> close() async => isClosed = true;

  @override
  Future<void> dispose() async => isClosed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_Media> _mediaOn(CallEngine engine) async {
  final media = _Media();
  engine.publisher = await lk_transport.Transport.create(
    (configuration, [constraints = const {}]) async => media,
    connectOptions: engine.connectOptions,
  );
  return media;
}

({CallEngine engine, _Signal signal, List<lk.DisconnectReason?> ended}) _engine(
  CallReturn comeback,
) {
  final signal = _Signal();
  final engine = CallEngine(
    roomOptions: const lk.RoomOptions(),
    signalClient: signal,
    comeback: comeback,
    askPauses: const [Duration(milliseconds: 1)],
  )
    ..url = 'ws://sfu.invalid'
    ..token = 'held';
  final ended = <lk.DisconnectReason?>[];
  engine.events.on<lk_events.EngineDisconnectedEvent>(
    (e) => ended.add(e.reason),
  );
  addTearDown(engine.dispose);
  return (engine: engine, signal: signal, ended: ended);
}

Future<void> _restart(CallEngine engine) =>
    engine.restartConnection().then<void>((_) {}, onError: (Object _) {});

void main() {
  test('dials a restart with the token the app answers', () async {
    final asked = <String>[];
    final call = _engine(CallReturn((held) async {
      asked.add(held);
      return 'fresh';
    }));

    await _restart(call.engine);

    expect(asked, ['held']);
    expect(call.signal.dialled, ['fresh']);
  });

  test('a refusal dials nothing and reports the call ended', () async {
    final call = _engine(CallReturn((_) async => null));

    await _restart(call.engine);
    await pumpEventQueue();

    expect(call.signal.dialled, isEmpty);
    expect(call.engine.isClosed, isTrue);
    expect(call.ended, [lk.DisconnectReason.disconnected]);
  });

  test('no answer dials nothing, and the next attempt asks again', () async {
    var asks = 0;
    final call = _engine(CallReturn((_) async {
      if (++asks == 1) throw TimeoutException('server away');
      return 'fresh';
    }));

    await expectLater(
      call.engine.restartConnection(),
      throwsA(isA<TimeoutException>()),
    );
    expect(call.signal.dialled, isEmpty);
    expect(call.engine.isClosed, isFalse);
    await _restart(call.engine);

    expect(call.signal.dialled, ['fresh']);
  });

  test('a resume asks too, since the SFU resumes by identity alone', () async {
    final call = _engine(CallReturn((_) async => null));

    await call.engine.resumeConnection(
      lk_internal.ClientDisconnectReason.signal,
    );
    await pumpEventQueue();

    expect(call.signal.dialled, isEmpty);
    expect(call.ended, [lk.DisconnectReason.disconnected]);
  });

  test('a leave while the question is out dials nothing', () async {
    final answer = Completer<String?>();
    final asked = Completer<void>();
    final comeback = CallReturn((_) {
      asked.complete();
      return answer.future;
    });
    final call = _engine(comeback);

    final restart = _restart(call.engine);
    await asked.future;
    comeback.end();
    answer.complete('fresh');
    await restart;

    expect(call.signal.dialled, isEmpty);
  });

  test('a call that was left neither resumes nor restarts', () async {
    var asks = 0;
    final comeback = CallReturn((_) async {
      asks++;
      return 'fresh';
    })
      ..end();
    final call = _engine(comeback);

    await call.engine.resumeConnection(
      lk_internal.ClientDisconnectReason.signal,
    );
    await call.engine.restartConnection();

    expect(asks, 0);
    expect(call.signal.dialled, isEmpty);
  });

  test('a server away for long costs no call while the media flows', () async {
    var asks = 0;
    final call = _engine(CallReturn((_) async {
      if (++asks <= 30) throw TimeoutException('server restarting');
      return 'fresh';
    }));
    final media = await _mediaOn(call.engine);

    await call.engine
        .resumeConnection(
          lk_internal.ClientDisconnectReason.signal,
        )
        .then<void>((_) {}, onError: (Object _) {});

    expect(asks, 31);
    expect(call.signal.dialled, ['fresh']);
    expect(media.isClosed, isFalse);
    expect(call.engine.isClosed, isFalse);
  });

  test('media that dies while the server is away goes back to the retries',
      () async {
    late final _Media media;
    var asks = 0;
    final call = _engine(CallReturn((_) async {
      if (++asks == 3) {
        media.state = rtc.RTCPeerConnectionState.RTCPeerConnectionStateFailed;
      }
      throw TimeoutException('server restarting');
    }));
    media = await _mediaOn(call.engine);

    await expectLater(
      call.engine.resumeConnection(lk_internal.ClientDisconnectReason.signal),
      throwsA(isA<TimeoutException>()),
    );
    expect(asks, 3);
  });

  test('a restart asks before it takes down media that flows', () async {
    late final _Media media;
    final closedAtAsk = <bool>[];
    final call = _engine(CallReturn((_) async {
      closedAtAsk.add(media.isClosed);
      return 'fresh';
    }));
    media = await _mediaOn(call.engine);

    await _restart(call.engine);

    expect(closedAtAsk, [false]);
    expect(call.signal.dialled, ['fresh']);
  });

  test('a leave ends the wait for a server that is away', () async {
    final asked = Completer<void>();
    final comeback = CallReturn((_) async {
      if (!asked.isCompleted) asked.complete();
      throw TimeoutException('server restarting');
    });
    final call = _engine(comeback);
    await _mediaOn(call.engine);

    final resume = call.engine.resumeConnection(
      lk_internal.ClientDisconnectReason.signal,
    );
    await asked.future;
    comeback.end();
    await resume;

    expect(call.signal.dialled, isEmpty);
  });

  test('a refused full reconnect tells the room that the call is over',
      () async {
    final call = _engine(CallReturn((_) async => null));
    final room = lk.Room(
      roomOptions: const lk.RoomOptions(),
      engine: call.engine,
    );
    final ended = <lk.DisconnectReason?>[];
    addTearDown(
      room.events.on<lk.RoomDisconnectedEvent>((e) => ended.add(e.reason)),
    );

    await call.engine.handleReconnect(
      lk_internal.ClientDisconnectReason.peerConnectionFailed,
    );
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (ended.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await pumpEventQueue();

    expect(ended, [lk.DisconnectReason.disconnected]);
  });
}
