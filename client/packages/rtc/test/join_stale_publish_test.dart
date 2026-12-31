// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A microphone publish can outlive the join it belonged to, and must not
/// report into the call that follows.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'support/session_fakes.dart';

class _Room extends InstantRoom {
  _Room(this.media);

  /// The media connection, which comes up or fails after the answer.
  final Completer<void> media;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) =>
      media.future;

  void answer() =>
      events.streamCtrl.add(lk.RoomConnectedEvent(room: this, metadata: null));
}

/// Holds every publish until the test answers it, as the SFU does.
class _Mic extends CountingMic {
  final publishes = <Completer<void>>[];

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) async {
    if (enabled) {
      final publish = Completer<void>();
      publishes.add(publish);
      await publish.future;
    }
    await super.setEnabled(enabled, options);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Mic mic;
  late _Room room;
  late VoiceSession session;

  Future<void> join() => session.join(url: 'wss://a.invalid', token: 't');

  /// The SFU's answer, which starts the publish.
  Future<void> answer() async {
    await pumpEventQueue();
    room.answer();
    await pumpEventQueue();
  }

  setUp(() async {
    mic = _Mic();
    session = VoiceSession(
      roomFactory: () => room = _Room(Completer<void>()),
      micPort: mic,
      audioDevices: NoDevices(),
      liveOutput: (room, device) async {},
      inputGate: InputGateMonitor.disabled(),
      osMicBlocked: () async => false,
      micRecoveryTiming:
          const MicRecoveryTiming(retryBase: Duration(minutes: 1)),
    );
    addTearDown(session.dispose);
    final failed = join();
    await answer();
    room.media.completeError(StateError('no media connection'));
    await failed;
    await pumpEventQueue();
    expect(session.state, VoiceSessionState.failed);
    expect(mic.publishes, hasLength(1));
  });

  Future<void> joinAgain(void Function(Completer<void> publish) settle) async {
    final joined = join();
    await answer();
    settle(mic.publishes.last);
    room.media.complete();
    await joined;
    await pumpEventQueue();
  }

  test('one that lands late does not clear the notice of the next call',
      () async {
    await joinAgain((publish) => publish.completeError('NotAllowedError'));
    expect(session.micFailure, MicFailureReason.permissionDenied);
    expect(session.micStatus, MicStatus.reconnecting);

    mic.publishes.first.complete();
    await pumpEventQueue();

    expect(session.micFailure, MicFailureReason.permissionDenied);
    expect(session.micStatus, MicStatus.reconnecting);
  });

  test('one that fails late puts no notice on the next call', () async {
    await joinAgain((publish) => publish.complete());
    expect(session.micFailure, isNull);

    mic.publishes.first.completeError('NotAllowedError');
    await pumpEventQueue();

    expect(session.micFailure, isNull);
    expect(session.lastError, isNot('NotAllowedError'));
  });
}
