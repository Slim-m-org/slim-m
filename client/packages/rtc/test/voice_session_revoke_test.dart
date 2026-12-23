// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Losing Speak mid-call closes what this client publishes for good: a grant
/// that follows opens nothing by itself, only the person's own ask does.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart' show pollUntil;

import 'support/no_audio_devices.dart';
import 'support/session_fakes.dart';
import 'support/sfu_mic.dart';

const _timing = MicRecoveryTiming(
  retryBase: Duration(milliseconds: 10),
  maxRetryDelay: Duration(milliseconds: 20),
  maxRetries: 4,
  captureProbe: Duration(milliseconds: 5),
  deviceDebounce: Duration(milliseconds: 5),
  restartRepublish: Duration(milliseconds: 100),
);

/// Long enough for every retry and a few probes at [_timing].
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 250));

class _PluggedDevices extends NoAudioDevices {
  const _PluggedDevices(this.changes);
  final Stream<void> changes;
  @override
  Stream<void> get onChange => changes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SfuMic mic;
  late GrantingRoom room;
  late VoiceSession session;
  late StreamController<void> plugged;
  late List<bool> cameraAsks;
  Completer<void>? cameraGate;

  setUp(() {
    mic = SfuMic();
    cameraAsks = [];
    cameraGate = null;
    room = GrantingRoom(camera: (enabled, _) async {
      cameraAsks.add(enabled);
      if (enabled) await cameraGate?.future;
    });
    plugged = StreamController<void>.broadcast();
    addTearDown(plugged.close);
    session = VoiceSession(
      roomFactory: () => room,
      micPort: mic,
      audioDevices: _PluggedDevices(plugged.stream),
      cameraTrackFactory: fakeCameraTrack,
      liveOutput: (room, device) async {},
      micRecoveryTiming: _timing,
      inputGate: InputGateMonitor.disabled(),
    );
    addTearDown(session.dispose);
  });

  Future<void> join({bool micOn = true, bool canPublish = true}) =>
      session.join(
        url: 'wss://a.invalid',
        token: 't',
        microphoneEnabled: micOn,
        canPublish: canPublish,
      );

  Future<void> permit(bool canPublish) async {
    mic.allowed = canPublish;
    room.permit(canPublish);
    await pumpEventQueue();
  }

  Future<void> expectStaysClosed() async {
    await _settle();
    plugged.add(null);
    await _settle();
    expect(mic.open, isFalse);
    expect(session.micStatus, MicStatus.ok);
  }

  test('a revoke, the unpublish and a grant leave the microphone closed',
      () async {
    await join();
    expect(mic.open, isTrue);

    await permit(false);
    mic.unpublish();
    await _settle();
    await permit(true);

    await expectStaysClosed();
    expect(mic.publishes, 1);
    expect(await session.setMicrophoneEnabled(true), isTrue);
    expect(mic.open, isTrue, reason: 'the person asked again');
  });

  test('a grant that beats the unpublish still finds the microphone closed',
      () async {
    await join();
    await permit(false);
    await permit(true);
    expect(mic.open, isFalse);

    mic.unpublish();

    await expectStaysClosed();
  });

  test('an unpublish that beats the revoke is not retried once it lands',
      () async {
    await join();
    mic
      ..allowed = false
      ..unpublish();
    await pumpEventQueue();
    await permit(false);
    await permit(true);

    await expectStaysClosed();
  });

  test('a revoke during a publish refuses it, whatever livekit answers',
      () async {
    await join(micOn: false);
    mic.publishGate = Completer<void>();
    final asked = session.setMicrophoneEnabled(true);
    await pumpEventQueue();

    room.permit(false);
    await pumpEventQueue();
    room.permit(true);
    mic.publishGate!.complete();

    expect(await asked, isFalse);
    await expectStaysClosed();
  });

  test("a revoke during the recovery's own retry ends the recovery", () async {
    await join();
    mic
      ..publishGate = Completer<void>()
      ..unpublish();
    await pollUntil(() => mic.publishes == 2);

    await permit(false);
    await permit(true);
    mic.publishGate!.complete();

    await expectStaysClosed();
  });

  test('a revoke while the recovery clears a dead track ends the recovery',
      () async {
    await join();
    mic.discardGate = Completer<void>();
    // The lost event with the publication still there, as after a failed restart.
    mic.unpublish();
    mic.published = true;
    await pollUntil(() => !mic.published);

    await permit(false);
    await permit(true);
    mic.discardGate!.complete();

    await expectStaysClosed();
  });

  test('a mute while the recovery clears a dead track stays a mute', () async {
    await join();
    mic.discardGate = Completer<void>();
    mic.unpublish();
    mic.published = true;
    await pollUntil(() => !mic.published);

    expect(await session.setMicrophoneEnabled(false), isTrue);
    mic.discardGate!.complete();

    await expectStaysClosed();
  });

  test('a microphone a full restart republishes after a revoke is closed',
      () async {
    await join();
    room.emit(const lk.RoomReconnectingEvent());
    mic.unpublish();
    await permit(false);
    await permit(true);

    mic
      ..published = true
      ..muted = false;
    room.published(lk.TrackSource.microphone);
    room.emit(const lk.RoomReconnectedEvent());

    await expectStaysClosed();
  });

  test('without Speak an ask to unmute opens nothing', () async {
    await join(micOn: false, canPublish: false);

    expect(await session.setMicrophoneEnabled(true), isFalse);
    expect(mic.publishes, 0);

    await permit(true);
    await expectStaysClosed();
  });

  test('a microphone lost while Speak stays comes back by itself', () async {
    await join();
    mic.unpublish();

    await pollUntil(() => mic.open);
    expect(mic.publishes, 2);
  });

  test('a grant repeated mid-call leaves an open microphone alone', () async {
    await join();
    await permit(true);
    await _settle();

    expect(mic.open, isTrue);
    expect(mic.publishes, 1);
  });

  test('a revoke turns the camera off and refuses it until a grant', () async {
    await join();
    expect(await session.setCameraEnabled(true), isTrue);

    await permit(false);
    expect(cameraAsks, [true, false]);
    expect(await session.setCameraEnabled(true), isFalse);
    expect(cameraAsks, [true, false]);

    await permit(true);
    await _settle();
    expect(cameraAsks, [true, false], reason: 'nobody asked for it again');
    expect(await session.setCameraEnabled(true), isTrue);
  });

  test('a camera a full restart republishes after a revoke is turned off',
      () async {
    await join();
    await session.setCameraEnabled(true);
    room.published(lk.TrackSource.camera);
    await pumpEventQueue();
    expect(cameraAsks, [true], reason: 'its own publish is left alone');

    await permit(false);
    await permit(true);
    room.published(lk.TrackSource.camera);
    await pumpEventQueue();

    expect(cameraAsks, [true, false, false]);
  });

  test('a camera still opening when Speak goes is turned off when it lands',
      () async {
    cameraGate = Completer<void>();
    await join();
    final asked = session.setCameraEnabled(true);
    await pumpEventQueue();

    await permit(false);
    await permit(true);
    cameraGate!.complete();

    expect(await asked, isFalse);
    expect(cameraAsks, [true, false, false]);
  });

  test('a revoke while the call connects joins it with everything off',
      () async {
    mic.publishGate = Completer<void>();
    final joining =
        session.join(url: 'wss://a.invalid', token: 't', cameraEnabled: true);
    await pollUntil(() => mic.publishes == 1);

    await permit(false);
    await permit(true);
    mic.publishGate!.complete();
    await joining;

    await expectStaysClosed();
    expect(cameraAsks, isEmpty);
  });
}
