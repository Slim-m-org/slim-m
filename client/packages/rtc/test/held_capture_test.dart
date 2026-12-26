// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A microphone that livekit restarts or stops during a call keeps its native
/// source until the call is over: freeing it earlier can lock the app up.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/src/held_capture.dart';
import 'package:slimm_rtc/src/mic_port.dart';
import 'package:slimm_rtc/src/replaced_captures.dart';

class _Track extends Fake implements rtc.MediaStreamTrack {
  bool stopped = false;
  @override
  String get id => 'mic';
  @override
  bool enabled = true;
  @override
  void Function()? onEnded;
  @override
  Future<void> stop() async => stopped = true;
}

class _Stream extends Fake implements rtc.MediaStream {
  bool disposed = false;
  @override
  String get id => 'stream';
  @override
  String get ownerTag => 'local';
  @override
  Future<void> dispose() async => disposed = true;
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalAudioTrack> {
  _Publication(this.track);
  @override
  final lk.LocalAudioTrack track;
  @override
  lk.TrackSource get source => lk.TrackSource.microphone;
}

class _Me extends Fake implements lk.LocalParticipant {
  _Me(this.audioTrackPublications);
  @override
  final List<lk.LocalTrackPublication<lk.LocalAudioTrack>>
      audioTrackPublications;
}

class _Room extends Fake implements lk.Room {
  _Room(this.localParticipant);
  @override
  final lk.LocalParticipant localParticipant;
}

void main() {
  late _Track native;
  late _Stream stream;
  late lk.LocalAudioTrack track;

  setUp(() async {
    native = _Track();
    stream = _Stream();
    track = lk.LocalAudioTrack(lk.TrackSource.microphone, stream, native,
        const lk.AudioCaptureOptions());
    await track.start();
    addTearDown(track.stop);
  });

  test('a held capture outlives a stop and is freed with the list', () async {
    final held = ReplacedCaptures();
    holdCapture(track, held);

    await track.stop();

    expect(native.stopped, isFalse);
    expect(stream.disposed, isFalse);
    await held.free();
    expect(native.stopped, isTrue);
    expect(stream.disposed, isTrue);
  });

  test('a mute still reaches a held capture', () async {
    holdCapture(track, ReplacedCaptures());

    await track.disable();
    expect(native.enabled, isFalse);
    await track.enable();
    expect(native.enabled, isTrue);
  });

  test('a capture livekit already let go of is not held', () async {
    await track.stop();
    final held = ReplacedCaptures();

    holdCapture(track, held);

    expect(held.length, 0);
  });

  test('holding twice frees once', () async {
    final held = ReplacedCaptures();
    holdCapture(track, held);
    holdCapture(track, held);
    expect(held.length, 1);
  });

  test('a released microphone keeps its source until the call is over',
      () async {
    final replaced = ReplacedCaptures();
    final mic = LiveKitMicPort(
      () => _Room(_Me([_Publication(track)])),
      replaced: replaced,
    );

    await mic.release();

    expect(track.isActive, isFalse);
    expect(native.stopped, isFalse);
    await replaced.free();
    expect(native.stopped, isTrue);
  });

  test('a restart leaves the old source to the end of the call', () async {
    final replaced = ReplacedCaptures();
    final mic = LiveKitMicPort(
      () => _Room(_Me([_Publication(track)])),
      replaced: replaced,
    );

    // Without a sender livekit refuses to restart, after which the old handles would be freed.
    await expectLater(
        mic.restart(const lk.AudioCaptureOptions()), throwsA(anything));
    await track.stop();

    expect(native.stopped, isFalse);
    expect(replaced.length, 1);
  });
}
