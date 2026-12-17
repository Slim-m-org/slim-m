// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How often a call reads the input gate: every 50 ms while a meter is shown,
/// otherwise every 100 ms with the mic open, for your own speaking ring.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'support/no_audio_devices.dart';

import 'support/session_fakes.dart';

class _FakeMic implements MicPort {
  @override
  Future<void> stopUnpublished() async {}

  bool published = false;
  bool muted = true;
  final enables = <(bool, lk.AudioCaptureOptions?)>[];
  final restarts = <bool>[];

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
  Future<void> restart(lk.AudioCaptureOptions options) async =>
      restarts.add(options.noiseSuppression);

  @override
  void adoptOptions(lk.AudioCaptureOptions options) {}

  @override
  Stream<void> get lost => const Stream.empty();

  @override
  void onRoomEvent(lk.RoomEvent event) {}

  @override
  Future<void> discard() async => published = false;

  @override
  Future<void> release() async {}

  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async {}
}

class _CountingGate {
  int polls = 0;

  Future<Object?> invoke(String method, [Object? args]) async {
    if (method == 'getInputGate') {
      polls++;
      return {'levelDb': -40.0, 'voice': false};
    }
    return null;
  }
}

const _tick = Duration(milliseconds: 2);

/// Polls land on the fake clock, so the counts are exact and no machine load can skew a ratio.
int _pollsIn(FakeAsync async, _CountingGate gate, Duration window) {
  final start = gate.polls;
  async.elapse(window);
  return gate.polls - start;
}

({_CountingGate gate, VoiceSession session}) _joinedSession(FakeAsync async) {
  final gate = _CountingGate();
  final session = VoiceSession(
    audioDevices: const NoAudioDevices(),
    roomFactory: ConnectlessRoom.new,
    micPort: _FakeMic(),
    inputGate: InputGateMonitor(
      interval: _tick,
      invoke: gate.invoke,
      supported: true,
    ),
  );
  unawaited(session.join(url: 'wss://a.invalid', token: 't'));
  async.flushMicrotasks();
  return (gate: gate, session: session);
}

const _window = Duration(milliseconds: 400);
const _settleAfterChange = Duration(milliseconds: 60);

void main() {
  test('a call with nothing displayed polls at half the display rate', () {
    fakeAsync((async) {
      final (:gate, :session) = _joinedSession(async);
      final watching = _pollsIn(async, gate, _window);
      session.setLevelDisplayed(true);
      final displayed = _pollsIn(async, gate, _window);
      expect(watching, lessThan(displayed));
      expect(watching, greaterThan(displayed ~/ 3),
          reason: 'the ring still reads');
      session.dispose();
    });
  });

  test('polling drops back when the meter goes away', () {
    fakeAsync((async) {
      final (:gate, :session) = _joinedSession(async);
      session.setLevelDisplayed(true);
      final displayed = _pollsIn(async, gate, _window);
      session.setLevelDisplayed(false);
      async.elapse(_settleAfterChange);
      final after = _pollsIn(async, gate, _window);
      expect(after, lessThan(displayed));
      session.dispose();
    });
  });

  test('automatic sensitivity reads at the display rate with no meter up', () {
    fakeAsync((async) {
      final (:gate, :session) = _joinedSession(async);
      final plain = _pollsIn(async, gate, _window);
      session.setAutoInputThreshold(true);
      async.elapse(_settleAfterChange);
      final auto = _pollsIn(async, gate, _window);
      session.setLevelDisplayed(true);
      async.elapse(_settleAfterChange);
      final displayed = _pollsIn(async, gate, _window);
      expect(auto, greaterThan(plain), reason: 'not the slower ring rate');
      expect(
        (auto - displayed).abs(),
        lessThanOrEqualTo(2),
        reason: 'the same reads whether or not Settings is open',
      );
      session.dispose();
    });
  });
}
