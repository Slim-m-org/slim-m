// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the session opens the microphone while Strong noise suppression is
/// chosen: rnnoise is a native gate flag that takes over from libwebrtc's own
/// suppression and auto gain, which come back when rnnoise does not run. The
/// real livekit track behind [LiveKitMicPort] needs a native audio stack and
/// stays untested here.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart' show pollUntil;
import 'support/no_audio_devices.dart';

import 'support/session_fakes.dart';

class _FakeMic implements MicPort {
  @override
  Future<void> stopUnpublished() async {}

  bool published = false;
  bool muted = true;
  final enables = <(bool, lk.AudioCaptureOptions?)>[];
  final restarts = <bool>[];
  final restartOptions = <lk.AudioCaptureOptions>[];
  final mutedReopens = <bool>[];

  @override
  bool get hasTrack => published;

  double? senderLevel;

  @override
  Future<double?> senderLevelDb() async => senderLevel;

  @override
  Future<double?> capturedSeconds() async => null;

  @override
  bool get open => published && !muted;

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) async {
    enables.add((enabled, options));
    published = true;
    muted = !enabled;
  }

  @override
  Future<void> restart(lk.AudioCaptureOptions options) async {
    restarts.add(options.noiseSuppression);
    restartOptions.add(options);
  }

  @override
  Future<void> release() async {}

  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async {
    mutedReopens.add(options.noiseSuppression);
    published = true;
    muted = true;
  }

  @override
  void adoptOptions(lk.AudioCaptureOptions options) {}

  @override
  Stream<void> get lost => const Stream.empty();

  @override
  void onRoomEvent(lk.RoomEvent event) {}

  @override
  Future<void> discard() async => published = false;
}

class _FakeGate {
  bool strongActive = true;
  bool strongestActive = false;
  bool answers = true;
  bool unavailable = false;
  double levelDb = -40;
  final configured = <bool>[];
  final strongest = <bool>[];

  Future<Object?> invoke(String method, [Object? args]) async {
    if (!answers) throw StateError('no capture chain in this build');
    if (method == 'setInputGate') {
      final map = args! as Map;
      configured.add(map['strongNoiseSuppression'] as bool);
      strongest.add(map['strongestNoiseSuppression'] as bool);
    }
    if (method == 'getInputGate') {
      return {
        'levelDb': levelDb,
        'voice': false,
        'strongNoiseSuppression': strongActive,
        'strongestNoiseSuppression': strongestActive,
        if (unavailable) 'unavailable': true,
      };
    }
    return null;
  }
}

const _poll = Duration(milliseconds: 2);

class _Rig {
  _Rig({bool gateSupported = true}) {
    session = VoiceSession(
      audioDevices: const NoAudioDevices(),
      roomFactory: ConnectlessRoom.new,
      micPort: mic,
      inputGate: InputGateMonitor(
        interval: _poll,
        invoke: gate.invoke,
        supported: gateSupported,
      ),
    );
  }

  final mic = _FakeMic();
  final gate = _FakeGate();
  late final VoiceSession session;

  Future<void> join({bool mic = true}) => session.join(
        url: 'wss://a.invalid',
        token: 't',
        microphoneEnabled: mic,
      );
}

Future<void> _quiet() =>
    Future<void>.delayed(const Duration(milliseconds: 120));

void main() {
  test('Strong active opens the capture without libwebrtc suppression',
      () async {
    final rig = _Rig();
    addTearDown(rig.session.dispose);
    rig.session.setStrongNoiseSuppression(true);
    await rig.join();
    await pollUntil(() => rig.gate.configured.isNotEmpty);
    await _quiet();
    final (enabled, options) = rig.mic.enables.single;
    expect(enabled, isTrue);
    expect(options!.noiseSuppression, isFalse);
    expect(options.echoCancellation, isTrue);
    expect(options.autoGainControl, isFalse,
        reason: 'the chain levels after suppression instead of auto gain');
    expect(rig.gate.configured.last, isTrue, reason: 'rnnoise is on natively');
    expect(rig.mic.restarts, isEmpty, reason: 'chosen before the join');
  });

  test('Strongest asks the native gate for both rnnoise and DeepFilterNet',
      () async {
    final rig = _Rig();
    addTearDown(rig.session.dispose);
    rig.session.setStrongNoiseSuppression(true, strongest: true);
    await rig.join();
    await pollUntil(() => rig.gate.configured.isNotEmpty);
    expect(rig.gate.configured.last, isTrue);
    expect(rig.gate.strongest.last, isTrue);
    rig.session.setStrongNoiseSuppression(true);
    await pollUntil(() => rig.gate.strongest.last == false);
    expect(rig.gate.configured.last, isTrue, reason: 'Strong stays on');
    expect(rig.mic.restarts, isEmpty);
  });

  test('hosts without the gate keep libwebrtc suppression and hold the device',
      () async {
    final ungated = _Rig(gateSupported: false);
    addTearDown(ungated.session.dispose);
    ungated.session.setStrongNoiseSuppression(true);
    await ungated.join();
    final options = ungated.mic.enables.single.$2!;
    expect(options.noiseSuppression, isTrue);
    expect(
      options.stopAudioCaptureOnMute,
      isFalse,
      reason: 'a mute holds the device for the grace period on every host',
    );
  });

  test(
      'switching Strong mid-call flips the gate flag and reopens the capture '
      'once, with both filters handed to the chain', () async {
    final rig = _Rig();
    addTearDown(rig.session.dispose);
    await rig.join();
    rig.session.setStrongNoiseSuppression(true);
    await pollUntil(() => rig.gate.configured.contains(true));
    await pollUntil(() => rig.mic.restarts.isNotEmpty);
    expect(rig.mic.restartOptions.single.autoGainControl, isFalse);
    expect(rig.mic.restartOptions.single.noiseSuppression, isFalse);
    await rig.session.setMicrophoneEnabled(false);
    rig.session.setStrongNoiseSuppression(false);
    await pollUntil(() => rig.gate.configured.last == false);
    await rig.session.setMicrophoneEnabled(true);
    await _quiet();
    expect(rig.mic.restarts, hasLength(1),
        reason: 'a muted mic is not restarted');
    expect(rig.mic.mutedReopens, isEmpty);
    expect(rig.mic.enables.last.$2!.autoGainControl, isTrue,
        reason: 'Standard gives auto gain back');
    expect(rig.mic.enables.last.$2!.noiseSuppression, isTrue,
        reason: 'and libwebrtc suppression');
  });

  group('when the filter does not run', () {
    Future<_Rig> joined({
      bool strongest = false,
      bool mic = true,
      void Function(_Rig rig)? prepare,
    }) async {
      final rig = _Rig();
      addTearDown(rig.session.dispose);
      rig.gate.strongActive = false;
      prepare?.call(rig);
      rig.session.setStrongNoiseSuppression(true, strongest: strongest);
      await rig.join(mic: mic);
      return rig;
    }

    test('libwebrtc suppression and auto gain come back, once', () async {
      final rig = await joined();
      await pollUntil(() => rig.mic.restarts.isNotEmpty);
      await _quiet();
      await _quiet();
      final options = rig.mic.restartOptions.single;
      expect(options.noiseSuppression, isTrue);
      expect(options.autoGainControl, isTrue);
      expect(rig.gate.configured.last, isTrue,
          reason: 'the choice still stands');
    });

    test('a gate that never answers counts as not running', () async {
      final rig = await joined(prepare: (rig) => rig.gate.answers = false);
      await pollUntil(() => rig.mic.restarts.isNotEmpty);
      expect(rig.mic.restarts, [true]);
    });

    test('before any sound reaches the filter there is no verdict', () async {
      final rig =
          await joined(prepare: (rig) => rig.gate.levelDb = kInputFloorDb);
      await _quiet();
      await _quiet();
      expect(rig.mic.restarts, isEmpty);
      rig.gate.levelDb = -40;
      await pollUntil(() => rig.mic.restarts.isNotEmpty);
      expect(rig.mic.restarts, [true]);
    });

    test('a browser chain that failed to load needs no sound to be known',
        () async {
      final rig = await joined(prepare: (rig) {
        rig.gate.unavailable = true;
        rig.gate.levelDb = kInputFloorDb;
      });
      await _quiet();
      expect(rig.mic.restarts, [true]);
    });

    test('Strongest without its model still has rnnoise and is left alone',
        () async {
      final rig = await joined(
        strongest: true,
        prepare: (rig) => rig.gate.strongActive = true,
      );
      await _quiet();
      await _quiet();
      expect(rig.mic.restarts, isEmpty);
    });

    test('silence is no reason: a running filter is never fallen back from',
        () async {
      final rig = await joined(
        prepare: (rig) => rig.gate
          ..strongActive = true
          ..levelDb = kInputFloorDb,
      );
      await _quiet();
      await _quiet();
      expect(rig.mic.restarts, isEmpty);
    });

    test('a member who turned suppression off keeps it off', () async {
      final rig = await joined(
        prepare: (rig) => rig.session.setVoiceProcessing(
          const VoiceProcessing(noiseSuppression: false),
        ),
      );
      await pollUntil(() => rig.mic.restarts.isNotEmpty);
      expect(rig.mic.restarts, [false], reason: 'only auto gain comes back');
    });

    test('the next call opens with libwebrtc suppression right away', () async {
      final rig = await joined();
      await pollUntil(() => rig.mic.restarts.isNotEmpty);
      await rig.session.leave();
      rig.mic.enables.clear();
      await rig.join();
      expect(rig.mic.enables.first.$2!.noiseSuppression, isTrue);
    });

    test('once it ran again, the next call trusts it', () async {
      final rig = await joined();
      await pollUntil(() => rig.mic.restarts.isNotEmpty);
      rig.gate.strongActive = true;
      await _quiet();
      expect(rig.mic.restarts, hasLength(1), reason: 'no reopen mid-call');
      await rig.session.leave();
      rig.mic.enables.clear();
      await rig.join();
      expect(rig.mic.enables.first.$2!.noiseSuppression, isFalse);
    });

    test('push to talk adds up over short presses', () async {
      final rig = await joined(mic: false);
      for (var i = 0; i < 40 && rig.mic.restarts.isEmpty; i++) {
        await rig.session.setMicrophoneEnabled(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await rig.session.setMicrophoneEnabled(false);
      }
      await rig.session.setMicrophoneEnabled(true);
      expect(
        rig.mic.restarts.contains(true) ||
            rig.mic.enables.last.$2!.noiseSuppression,
        isTrue,
      );
    });
  });

  test('push to talk reopens the ready capture once for Strong, muted',
      () async {
    final rig = _Rig();
    addTearDown(rig.session.dispose);
    rig.session.setInputGate(enabled: false, thresholdDb: -50);
    await rig.session.setKeepMicReady(true);
    await rig.join(mic: false);
    expect(rig.mic.mutedReopens, [true]);
    rig.session.setStrongNoiseSuppression(true);
    await _quiet();
    expect(rig.mic.mutedReopens, [true, false],
        reason: 'reopened muted so both go off before the key is held');
    await rig.session.setMicrophoneEnabled(true);
    expect(rig.mic.enables.last.$2!.noiseSuppression, isFalse);
    expect(rig.mic.enables.last.$2!.autoGainControl, isFalse);
    expect(rig.mic.restarts, isEmpty, reason: 'never restarted while muted');
  });
}
