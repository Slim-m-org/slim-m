// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Cancelling a join mid-connect, then joining again at once.
///
/// livekit's connect does not end when its room disconnects: it waits out its
/// own timeouts, 10 s each, and the next join queued behind it on "Connecting".
library;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/core/signal_client.dart' as lk_signal;
// ignore: implementation_imports
import 'package:livekit_client/src/proto/livekit_models.pb.dart' as lk_models;
// ignore: implementation_imports
import 'package:livekit_client/src/support/websocket.dart' as lk_ws;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/call_engine.dart';
import 'package:slimm_rtc/src/voice_call_flow.dart' show kLeaveGoodbyeWait;

import 'support/no_audio_devices.dart';

/// A signalling server that never answers, as on a network that stalls mid-connect.
class _SilentSignal extends lk_signal.SignalClient {
  _SilentSignal() : super(lk_ws.LiveKitWebSocket.connect);

  @override
  Future<void> connect(
    String uriString,
    String token, {
    required lk.ConnectOptions connectOptions,
    required lk.RoomOptions roomOptions,
    bool reconnect = false,
    lk_models.ReconnectReason? reconnectReason,
  }) =>
      Completer<void>().future;
}

/// A room whose leave the SFU takes at once.
///
/// livekit's own disconnect, before the signal socket opened, waits for an
/// event it emitted before it listened; [kLeaveGoodbyeWait] caps that wait,
/// and it is not what this suite is about.
class _QuickLeaveRoom extends lk.Room {
  _QuickLeaveRoom({super.engine});

  @override
  Future<void> disconnect() => engine.disconnect();
}

/// A room whose connect stalls, as on a network that stalls mid-connect.
class _StalledRoom extends _QuickLeaveRoom {
  _StalledRoom()
      : super(
          engine: CallEngine(
            roomOptions: const lk.RoomOptions(),
            signalClient: _SilentSignal(),
          ),
        );
}

/// A room that connects at once and logs it.
class _QuickRoom extends _QuickLeaveRoom {
  _QuickRoom(this.log);
  final List<String> log;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async =>
      log.add('connect $token');
}

class _NoProbe extends ConnectivityPlatform {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a leave mid-connect ends the connect at once', () async {
    final engine = CallEngine(
      roomOptions: const lk.RoomOptions(),
      signalClient: _SilentSignal(),
    );
    addTearDown(engine.dispose);
    final ended = expectLater(
      engine
          .connect('wss://lk.invalid', 't')
          .timeout(const Duration(seconds: 1)),
      throwsA(isA<CallClosedWhileConnecting>()),
    );
    await pumpEventQueue();

    await engine.disconnect();
    await ended;
  });

  test('a connect points the connectivity guard at the host it dials',
      () async {
    final previous = ConnectivityPlatform.instance;
    addTearDown(() => ConnectivityPlatform.instance = previous);
    final guard = GuardedConnectivity(_NoProbe());
    ConnectivityPlatform.instance = guard;
    final engine = CallEngine(
      roomOptions: const lk.RoomOptions(),
      signalClient: _SilentSignal(),
    );
    addTearDown(engine.dispose);

    unawaited(engine.connect('wss://lk.invalid:7880', 't').catchError((_) {}));
    await pumpEventQueue();

    expect(guard.callUrl, Uri.parse('wss://lk.invalid:7880'));
    await engine.disconnect();
  });

  test('a join cancelled mid-connect does not hold up the next one', () async {
    final log = <String>[];
    var built = 0;
    final session = VoiceSession(
      audioDevices: const NoAudioDevices(),
      roomFactory: () => ++built == 1 ? _StalledRoom() : _QuickRoom(log),
    );
    addTearDown(session.dispose);
    final cancelled = session.join(url: 'wss://lk.invalid', token: 'cancelled');
    await pumpEventQueue();
    expect(session.state, VoiceSessionState.connecting);

    final leaving = session.leave();
    final rejoined = session.join(url: 'wss://lk.invalid', token: 'rejoin');
    await Future.wait([cancelled, leaving, rejoined])
        .timeout(const Duration(seconds: 1));

    expect(log, ['connect rejoin'],
        reason: 'livekit times the cancelled connect out only after 10 s');
    expect(session.state, VoiceSessionState.connected);
  });
}
