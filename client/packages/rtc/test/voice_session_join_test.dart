// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A join stamps its stages in order, and still publishes the microphone the
/// person chose.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'support/session_fakes.dart';

class _GatedRoom extends ConnectlessRoom {
  _GatedRoom(this.gate);

  final Completer<void> gate;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) =>
      gate.future;
}

class _Mic implements MicPort {
  @override
  Future<void> stopUnpublished() async {}

  final published = <lk.AudioCaptureOptions?>[];
  bool hasTrackNow = false;

  @override
  bool get hasTrack => hasTrackNow;
  @override
  bool get open => hasTrackNow;
  @override
  Future<double?> senderLevelDb() async => null;

  @override
  Future<double?> capturedSeconds() async => null;

  /// Holds an open until completed, then fails it when [enableFails].
  Completer<void>? enableGate;
  bool enableFails = false;

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) async {
    if (enabled) {
      await enableGate?.future;
      if (enableFails) throw StateError('the publish got no answer');
      published.add(options);
    }
    hasTrackNow = enabled;
  }

  @override
  Future<void> restart(lk.AudioCaptureOptions options) async {}
  @override
  Future<void> release() async {}
  int reopens = 0;
  Completer<void>? reopenGate;
  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async {
    reopens++;
    await reopenGate?.future;
  }

  @override
  void adoptOptions(lk.AudioCaptureOptions options) {}
  @override
  Stream<void> get lost => const Stream.empty();
  @override
  void onRoomEvent(lk.RoomEvent event) {}
  @override
  Future<void> discard() async {}
}

class _Devices implements AudioDevices {
  /// Holds the device list, which opening a chosen microphone reads first.
  Completer<void>? listGate;

  @override
  Future<List<AudioDevice>> inputs() async {
    await listGate?.future;
    return const [
      AudioDevice(id: 'mic-1', label: 'Headset'),
      AudioDevice(id: 'mic-2', label: 'Desk'),
    ];
  }

  @override
  Future<List<AudioDevice>> outputs() async => const [];
  @override
  Future<AudioDevice?> systemDefaultInput() async => null;
  @override
  Future<AudioDevice?> systemDefaultOutput() async => null;
  @override
  Stream<void> get onChange => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Mic mic;
  late _Devices devices;
  late Completer<void> gate;
  late JoinTimings timings;
  late VoiceSession session;

  setUp(() async {
    mic = _Mic();
    devices = _Devices();
    gate = Completer<void>();
    timings = JoinTimings();
    session = VoiceSession(
      roomFactory: () => _GatedRoom(gate),
      micPort: mic,
      audioDevices: devices,
      liveOutput: (room, device) async {},
      joinTimings: timings,
      inputGate: InputGateMonitor.disabled(),
    );
    addTearDown(session.dispose);
    await session.selectAudioInputDevice(
      const AudioDevice(id: 'mic-2', label: 'Desk'),
    );
  });

  Future<void> join({bool micOn = true}) => session.join(
        url: 'wss://a.invalid',
        token: 't',
        microphoneEnabled: micOn,
      );

  test('the chosen microphone is the one published', () async {
    final joined = join();
    gate.complete();
    await joined;

    expect(mic.published.single?.deviceId, 'mic-2');
  });

  test('a join with the microphone off publishes nothing', () async {
    final joined = join(micOn: false);
    gate.complete();
    await joined;

    expect(mic.published, isEmpty);
  });

  test('a mute asked while the call connects is what the join opens with',
      () async {
    final joined = join();
    await pumpEventQueue();
    expect(session.state, VoiceSessionState.connecting);

    expect(await session.setMicrophoneEnabled(false), isTrue);
    gate.complete();
    await joined;

    expect(mic.published, isEmpty,
        reason: 'the person muted, so the join must not open the microphone');
    expect(mic.open, isFalse);
  });

  test('a mute asked before the room exists is kept too', () async {
    late final Future<bool> muted;
    final listening = session.states
        .where((s) => s == VoiceSessionState.connecting)
        .listen((_) => muted = session.setMicrophoneEnabled(false));
    addTearDown(listening.cancel);

    final joined = join();
    await pumpEventQueue();
    gate.complete();
    await joined;

    expect(await muted, isTrue);
    expect(mic.published, isEmpty);
  });

  test('a mute asked while the join reads the devices to open the mic wins',
      () async {
    final joined = join();
    await pumpEventQueue();
    devices.listGate = Completer<void>();
    gate.complete();
    await pumpEventQueue();
    expect(session.state, VoiceSessionState.connecting);

    final muted = session.setMicrophoneEnabled(false);
    devices.listGate!.complete();
    await joined;

    expect(await muted, isTrue);
    expect(mic.published, isEmpty,
        reason: 'the mute came after the join asked to open, so it wins');
    expect(mic.open, isFalse);
  });

  test('an unmute asked while a muted call connects opens the microphone',
      () async {
    final joined = join(micOn: false);
    await pumpEventQueue();

    expect(await session.setMicrophoneEnabled(true), isTrue);
    mic.hasTrackNow = false;
    gate.complete();
    await joined;

    expect(mic.open, isTrue);
  });

  test('an unmute while connecting waits for the join to publish', () async {
    var now = Duration.zero;
    final clocked = JoinTimings(clock: () => now);
    final early = VoiceSession(
      roomFactory: () => _GatedRoom(gate),
      micPort: mic,
      audioDevices: devices,
      liveOutput: (room, device) async {},
      joinTimings: clocked,
      inputGate: InputGateMonitor.disabled(),
    );
    addTearDown(early.dispose);
    clocked.begin();
    final joined = early.join(
        url: 'wss://a.invalid', token: 't', microphoneEnabled: false);
    await pumpEventQueue();

    now = const Duration(seconds: 1);
    expect(await early.setMicrophoneEnabled(true), isTrue);
    expect(mic.published, isEmpty, reason: 'there is no room to publish into');
    now = const Duration(seconds: 2);
    gate.complete();
    await joined;
    clocked.finish();

    expect(mic.published, hasLength(1));
    final millis = clocked.last!.millis;
    expect(millis[JoinStage.micPublished],
        greaterThanOrEqualTo(millis[JoinStage.connected]!));
  });

  test('a mute asked while the join\'s own open is failing is not retried open',
      () async {
    final slow = VoiceSession(
      roomFactory: () => _GatedRoom(gate),
      micPort: mic,
      audioDevices: _Devices(),
      liveOutput: (room, device) async {},
      inputGate: InputGateMonitor.disabled(),
      micRecoveryTiming: const MicRecoveryTiming(
        retryBase: Duration(milliseconds: 10),
      ),
    );
    addTearDown(slow.dispose);
    mic
      ..enableGate = Completer<void>()
      ..enableFails = true;
    final joined = slow.join(url: 'wss://a.invalid', token: 't');
    gate.complete();
    await pumpEventQueue();

    await slow.setMicrophoneEnabled(false);
    mic.enableGate!.complete();
    await joined;
    mic.enableFails = false;
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(mic.published, isEmpty);
    expect(slow.micStatus, MicStatus.ok);
  });

  test('a mute from an earlier call does not carry into the next join',
      () async {
    final joined = join();
    await pumpEventQueue();
    await session.setMicrophoneEnabled(false);
    gate.complete();
    await joined;
    await session.leave();

    gate = Completer<void>()..complete();
    await join();

    expect(mic.open, isTrue);
  });

  test('the stages are stamped in the order the join reaches them', () async {
    timings.begin();
    final joined = join();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    gate.complete();
    await joined;
    timings.finish();

    final millis = timings.last!.millis;
    final order = [
      JoinStage.click,
      JoinStage.connectStarted,
      JoinStage.connected,
      JoinStage.micPublished,
    ];
    expect(millis.keys.toSet(), order.toSet());
    final values = [for (final stage in order) millis[stage]!];
    expect([...values]..sort(), values);
  });

  test('a join that replaces a live room keeps its own timings', () async {
    gate.complete();
    timings.begin();
    await join();
    timings.begin();
    await join();
    timings.finish();

    expect(timings.last!.millis, contains(JoinStage.connected));
    expect(timings.last!.millis, contains(JoinStage.micPublished));
  });

  test('two overlapping primes of the muted mic open it once', () async {
    gate.complete();
    await join(micOn: false);
    mic.reopenGate = Completer<void>();

    final first = session.setKeepMicReady(true);
    final second = session.setKeepMicReady(true);
    mic.reopenGate!.complete();
    await Future.wait([first, second]);

    expect(mic.reopens, 1);
  });

  test('a slow push-to-talk prime does not hold the call from connected',
      () async {
    gate.complete();
    await session.setKeepMicReady(true);
    mic.reopenGate = Completer<void>();
    final states = <VoiceSessionState>[];
    final sub = session.states.listen(states.add);
    addTearDown(sub.cancel);

    final joined = join(micOn: false);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(states, contains(VoiceSessionState.connected));
    expect(mic.reopens, 1);
    mic.reopenGate!.complete();
    await joined;
  });
}
