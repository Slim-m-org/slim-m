// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Studio is a layer over the person's own filters: everything off at the capture
/// and in the chain while it is on, their choices back when it is left.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'support/session_fakes.dart';

class _Mic implements MicPort {
  @override
  Future<void> stopUnpublished() async {}

  bool published = false;
  bool muted = true;
  final restarts = <lk.AudioCaptureOptions>[];

  @override
  bool get hasTrack => published;
  @override
  bool get open => published && !muted;
  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) async {
    published = true;
    muted = !enabled;
  }

  @override
  Future<void> restart(lk.AudioCaptureOptions options) async =>
      restarts.add(options);
  @override
  Future<void> release() async {}
  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async =>
      published = true;
  @override
  void adoptOptions(lk.AudioCaptureOptions options) {}
  @override
  Future<double?> senderLevelDb() async => null;
  @override
  Future<double?> capturedSeconds() async => null;
  @override
  Stream<void> get lost => const Stream.empty();
  @override
  void onRoomEvent(lk.RoomEvent event) {}
  @override
  Future<void> discard() async => published = false;
}

class _NoDevices implements AudioDevices {
  @override
  Future<List<AudioDevice>> inputs() async => const [];
  @override
  Future<List<AudioDevice>> outputs() async => const [];
  @override
  Future<AudioDevice?> systemDefaultInput() async => null;
  @override
  Future<AudioDevice?> systemDefaultOutput() async => null;
  @override
  Stream<void> get onChange => const Stream.empty();
}

class _Gate {
  final configured = <Map<Object?, Object?>>[];

  Future<Object?> invoke(String method, [Object? args]) async {
    if (method == 'setInputGate') configured.add(args! as Map);
    return null;
  }
}

Future<(VoiceSession, _Mic, _Gate)> _joined({bool nativeGate = true}) async {
  final mic = _Mic();
  final gate = _Gate();
  final session = VoiceSession(
    roomFactory: ConnectlessRoom.new,
    micPort: mic,
    audioDevices: _NoDevices(),
    inputGate: InputGateMonitor(invoke: gate.invoke, supported: nativeGate),
    micReleaseGrace: const Duration(hours: 1),
  );
  await session.join(
      url: 'wss://a.invalid', token: 't', microphoneEnabled: true);
  return (session, mic, gate);
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void _expectUntouched(_Mic mic, _Gate gate) {
  final opened = mic.restarts.last;
  expect(opened.echoCancellation, isFalse);
  expect(opened.autoGainControl, isFalse);
  expect(opened.noiseSuppression, isFalse);
  expect(opened.highPassFilter, isFalse);
  final chain = gate.configured.last;
  expect(chain['enabled'], isFalse);
  expect(chain['dynamics'], isFalse);
  expect(chain['strongNoiseSuppression'], isFalse);
  expect(chain['strongestNoiseSuppression'], isFalse);
  expect(chain['levelAfterSuppression'], isFalse);
}

void main() {
  test('Studio turns every filter off and reopens the capture once', () async {
    final (session, mic, gate) = await _joined();
    session.setStrongNoiseSuppression(true);
    await _settle();

    session.setStudioMicrophone(true);
    await _settle();

    expect(mic.restarts, hasLength(2));
    _expectUntouched(mic, gate);
  });

  test('later changes to the own switches do not reach a Studio microphone',
      () async {
    final (session, mic, gate) = await _joined();
    session.setStudioMicrophone(true);
    await _settle();

    session.setInputGate(enabled: true, thresholdDb: -40);
    session.setEvenOutLoudSounds(true);
    session.setStrongNoiseSuppression(true, strongest: true);
    await session.setVoiceProcessing(
      const VoiceProcessing(autoGainControl: false),
    );
    await _settle();

    _expectUntouched(mic, gate);
  });

  test('leaving Studio gives the own choices back', () async {
    final (session, mic, gate) = await _joined();
    await session.setVoiceProcessing(
      const VoiceProcessing(autoGainControl: false),
    );
    session.setEvenOutLoudSounds(false);
    session.setStudioMicrophone(true);
    await _settle();

    session.setStudioMicrophone(false);
    await _settle();

    final opened = mic.restarts.last;
    expect(opened.echoCancellation, isTrue);
    expect(opened.autoGainControl, isFalse);
    expect(opened.noiseSuppression, isTrue);
    expect(gate.configured.last['enabled'], isTrue);
    expect(gate.configured.last['dynamics'], isFalse);
  });

  test('a muted microphone stays muted through the switch', () async {
    final (session, mic, _) = await _joined();
    await session.setMicrophoneEnabled(false);

    session.setStudioMicrophone(true);
    await _settle();

    expect(mic.muted, isTrue);
    expect(mic.restarts, isEmpty);
  });

  test('a room built under Studio publishes the microphone at 128 kbps', () {
    final switching = AudioDeviceSwitching(_NoDevices());
    int? bitrate() => switching
        .roomOptions(const lk.RoomOptions())
        .defaultAudioPublishOptions
        .encoding
        ?.maxBitrate;
    final usual = bitrate();

    switching.studio = () => true;

    expect(bitrate(), kStudioMicrophoneBitrate);
    expect(usual, isNot(kStudioMicrophoneBitrate));
    // livekit_client inverts the flag: true switches redundant audio off.
    expect(
        switching
            .roomOptions(const lk.RoomOptions())
            .defaultAudioPublishOptions
            .red,
        isTrue);
  });

  test('a host without the native chain has no Studio', () async {
    final (session, mic, _) = await _joined(nativeGate: false);

    session.setStudioMicrophone(true);
    await _settle();

    expect(mic.restarts, isEmpty);
  });
}
