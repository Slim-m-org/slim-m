// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The input gate monitor over a fake platform channel, and how its voice
/// reading decides the local speaking ring.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';
import 'dart:async';

class _FakeGate {
  final calls = <(String, Object?)>[];
  double levelDb = -70;
  bool voice = false;
  bool? strongNoiseSuppression;
  bool? strongestNoiseSuppression;
  double? levelerGainDb;
  bool fail = false;
  bool unavailable = false;

  Future<Object?> invoke(String method, [Object? args]) async {
    calls.add((method, args));
    if (fail) throw StateError('no gate in this build');
    if (method == 'getInputGate') {
      return {
        'levelDb': levelDb,
        'voice': voice,
        if (unavailable) 'unavailable': true,
        if (strongNoiseSuppression != null)
          'strongNoiseSuppression': strongNoiseSuppression,
        if (strongestNoiseSuppression != null)
          'strongestNoiseSuppression': strongestNoiseSuppression,
        if (levelerGainDb != null) 'levelerGainDb': levelerGainDb,
      };
    }
    return null;
  }
}

void main() {
  test(
      'configure sends the threshold, whether to silence, and whether to '
      'even out loud sounds', () async {
    final fake = _FakeGate();
    final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
    await gate.configure(enabled: true, thresholdDb: -42, dynamics: false);
    expect(fake.calls.single.$1, 'setInputGate');
    expect(fake.calls.single.$2, {
      'enabled': true,
      'thresholdDb': -42.0,
      'dynamics': false,
      'strongNoiseSuppression': false,
      'strongestNoiseSuppression': false,
      'levelAfterSuppression': false,
      'lowDelay': false,
    });
  });

  test('configure asks the chain to level after suppression when told to',
      () async {
    final fake = _FakeGate();
    final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
    await gate.configure(
      enabled: true,
      thresholdDb: -50,
      dynamics: true,
      strongNoiseSuppression: true,
      levelAfterSuppression: true,
    );
    expect((fake.calls.single.$2! as Map)['levelAfterSuppression'], isTrue);
  });

  test('a reading carries the leveler gain, zero when the build has none', () {
    fakeAsync((async) {
      final fake = _FakeGate();
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      final gains = <double>[];
      gate.readings.listen((r) => gains.add(r.levelerGainDb));
      gate.start(() {});
      async.elapse(const Duration(milliseconds: 60));
      fake.levelerGainDb = 7.5;
      async.elapse(const Duration(milliseconds: 60));
      gate.stop();
      expect(gains.first, 0.0);
      expect(gains.last, 7.5);
    });
  });

  test('configure asks for strong noise suppression when told to', () async {
    final fake = _FakeGate();
    final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
    await gate.configure(
      enabled: false,
      thresholdDb: -50,
      dynamics: true,
      strongNoiseSuppression: true,
    );
    expect((fake.calls.single.$2! as Map)['strongNoiseSuppression'], isTrue);
  });

  test('a reading carries whether strong suppression ran, false if unsent', () {
    fakeAsync((async) {
      final fake = _FakeGate();
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      final active = <bool>[];
      gate.readings.listen((r) => active.add(r.strongActive));
      gate.start(() {});

      async.elapse(const Duration(milliseconds: 60));
      fake.strongNoiseSuppression = true;
      async.elapse(const Duration(milliseconds: 60));
      fake.strongNoiseSuppression = false;
      async.elapse(const Duration(milliseconds: 60));
      gate.stop();

      expect(active.first, isFalse, reason: 'an older native build has no key');
      expect(active, contains(true));
      expect(active.last, isFalse);
    });
  });

  test('a chain that is not running reads as unmeasured, not as silence', () {
    fakeAsync((async) {
      final fake = _FakeGate()..unavailable = true;
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      final measured = <bool>[];
      gate.readings.listen((r) => measured.add(r.measured));
      gate.start(() {});
      expect(gate.measured, isTrue, reason: 'until a reading says otherwise');

      async.elapse(const Duration(milliseconds: 60));

      expect(measured, [false]);
      expect(gate.measured, isFalse);
      fake.unavailable = false;
      async.elapse(const Duration(milliseconds: 60));
      expect(gate.measured, isTrue);
      gate.stop();
    });
  });

  test('an unmeasured gate gives no local voice, so the SFU report is used',
      () {
    fakeAsync((async) {
      final fake = _FakeGate()..unavailable = true;
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      gate.start(() {});
      async.elapse(const Duration(milliseconds: 60));
      expect(gate.localVoice, isNull);

      fake.unavailable = false;
      async.elapse(const Duration(milliseconds: 60));
      expect(gate.localVoice, isFalse);
      gate.stop();
    });
  });

  test('configure asks for Strongest when told to', () async {
    final fake = _FakeGate();
    final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
    await gate.configure(
      enabled: true,
      thresholdDb: -50,
      dynamics: true,
      strongNoiseSuppression: true,
      strongestNoiseSuppression: true,
    );
    expect((fake.calls.single.$2! as Map)['strongestNoiseSuppression'], isTrue);
  });

  test('a reading carries whether DeepFilterNet ran, false if unsent', () {
    fakeAsync((async) {
      final fake = _FakeGate();
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      final active = <bool>[];
      gate.readings.listen((r) => active.add(r.strongestActive));
      gate.start(() {});

      async.elapse(const Duration(milliseconds: 60));
      fake.strongestNoiseSuppression = true;
      async.elapse(const Duration(milliseconds: 60));
      gate.stop();

      expect(active.first, isFalse, reason: 'an older native build has no key');
      expect(active.last, isTrue);
    });
  });

  test('Strongest is offered on the desktop plugin', () {
    expect(supportsStrongestNoiseSuppression, isTrue,
        reason: 'tests run on Linux');
  });

  test('an unsupported host never reaches the platform', () {
    fakeAsync((async) {
      final fake = _FakeGate();
      final gate = InputGateMonitor(invoke: fake.invoke, supported: false);
      gate.configure(enabled: true, thresholdDb: -42, dynamics: true);
      gate.start(() {});
      async.elapse(const Duration(seconds: 1));
      expect(fake.calls, isEmpty);
      expect(gate.running, isFalse);
    });
  });

  test('polling reports levels and calls back only when voice flips', () {
    fakeAsync((async) {
      final fake = _FakeGate();
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      final levels = <double>[];
      gate.readings.listen((r) => levels.add(r.levelDb));
      var flips = 0;
      gate.start(() => flips++);

      async.elapse(const Duration(milliseconds: 160));
      expect(levels, [-70.0, -70.0, -70.0]);
      expect(flips, 0);

      fake
        ..voice = true
        ..levelDb = -30;
      async.elapse(const Duration(milliseconds: 100));
      expect(gate.voice, isTrue);
      expect(flips, 1, reason: 'two loud reads, one flip');

      gate.stop();
      expect(gate.voice, isFalse, reason: 'a stopped gate hears nothing');
      final count = fake.calls.length;
      async.elapse(const Duration(seconds: 1));
      expect(fake.calls.length, count);
    });
  });

  group('poll rate', () {
    int polls(_FakeGate fake) =>
        fake.calls.where((c) => c.$1 == 'getInputGate').length;

    test('display polls every 50 ms, watch once a second, and it can switch',
        () {
      fakeAsync((async) {
        final fake = _FakeGate();
        final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
        final steps = <Duration>[];
        gate.readings.listen((r) => steps.add(r.step));
        gate.start(() {});

        async.elapse(const Duration(seconds: 1));
        expect(polls(fake), 20, reason: 'display: 20 a second');
        expect(gate.fast, isTrue);

        gate.setRate(InputGateRate.ring);
        final before = polls(fake);
        async.elapse(const Duration(seconds: 1));
        expect(polls(fake) - before, 10, reason: 'ring: 10 a second');
        expect(gate.fast, isTrue, reason: 'fast enough to light your own ring');
        expect(steps.last, const Duration(milliseconds: 100));

        gate.setRate(InputGateRate.off);
        final stopped = polls(fake);
        async.elapse(const Duration(seconds: 1));
        expect(polls(fake) - stopped, 0, reason: 'off: nothing reads');
        expect(gate.fast, isFalse);

        gate.setRate(InputGateRate.display);
        final again = polls(fake);
        async.elapse(const Duration(seconds: 1));
        expect(polls(fake) - again, 20, reason: 'display resumes at once');
        gate.stop();
      });
    });

    test('a rate chosen before start applies when it starts', () {
      fakeAsync((async) {
        final fake = _FakeGate();
        final gate = InputGateMonitor(invoke: fake.invoke, supported: true)
          ..setRate(InputGateRate.ring);
        gate.start(() {});
        async.elapse(const Duration(seconds: 1));
        expect(polls(fake), 10);
        gate.stop();
      });
    });
  });

  test('repeated platform errors stop polling instead of retrying forever', () {
    fakeAsync((async) {
      final fake = _FakeGate()..fail = true;
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      gate.start(() {});
      async.elapse(const Duration(milliseconds: 500));
      expect(fake.calls.length, 3);
      expect(gate.running, isFalse);
    });
  });

  test('the meter spans the floor to full scale', () {
    expect(inputLevelFraction(kInputFloorDb), 0);
    expect(inputLevelFraction(-40), 0.5);
    expect(inputLevelFraction(0), 1);
    expect(inputLevelFraction(-200), 0);
  });

  group('isSpeakingNow', () {
    test('the gate wins over a lagging SFU report', () {
      expect(
        isSpeakingNow(
          reported: false,
          level: 0,
          sensitivity: 1,
          muted: false,
          isLocal: true,
          voice: true,
        ),
        isTrue,
      );
      expect(
        isSpeakingNow(
          reported: true,
          level: 1,
          sensitivity: 1,
          muted: false,
          isLocal: true,
          voice: false,
        ),
        isFalse,
      );
    });

    test('a muted mic never lights the ring, whatever the gate hears', () {
      expect(
        isSpeakingNow(
          reported: false,
          level: 0,
          sensitivity: 1,
          muted: true,
          isLocal: true,
          voice: true,
        ),
        isFalse,
      );
    });

    test('without a gate the SFU report and threshold decide', () {
      expect(
        isSpeakingNow(
          reported: true,
          level: 0.3,
          sensitivity: 0.5,
          muted: false,
          isLocal: true,
        ),
        isFalse,
      );
      expect(
        isSpeakingNow(
          reported: true,
          level: 0.6,
          sensitivity: 0.5,
          muted: false,
          isLocal: true,
        ),
        isTrue,
      );
    });

    test('your own sensitivity never hides someone else speaking', () {
      expect(
        isSpeakingNow(
          reported: true,
          level: 0.05,
          sensitivity: 0,
          muted: false,
          isLocal: false,
        ),
        isTrue,
        reason: 'the setting says it only changes your own ring',
      );
      expect(
        isSpeakingNow(
          reported: false,
          level: 1,
          sensitivity: 1,
          muted: false,
          isLocal: false,
        ),
        isFalse,
      );
    });
  });

  test('one failed read does not end monitoring', () {
    fakeAsync((async) {
      final fake = _FakeGate();
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      gate.start(() {});
      async.elapse(const Duration(milliseconds: 100));
      fake.fail = true;
      async.elapse(const Duration(milliseconds: 60));
      fake.fail = false;
      async.elapse(const Duration(milliseconds: 500));
      expect(gate.running, isTrue);
      expect(fake.calls.length, greaterThan(5));
      gate.stop();
    });
  });

  test('giving up after repeated failures clears a voice state that was on',
      () {
    fakeAsync((async) {
      final fake = _FakeGate()..voice = true;
      var flips = 0;
      final gate = InputGateMonitor(invoke: fake.invoke, supported: true);
      gate.start(() => flips++);
      async.elapse(const Duration(milliseconds: 100));
      expect(gate.voice, isTrue);
      final before = flips;
      fake.fail = true;
      async.elapse(const Duration(milliseconds: 500));
      expect(gate.running, isFalse);
      expect(gate.voice, isFalse);
      expect(flips, before + 1, reason: 'the ring is told it went quiet');
    });
  });

  test('a read that never completes times out and polling goes on', () {
    fakeAsync((async) {
      var reads = 0;
      final gate = InputGateMonitor(
        invoke: (method, [args]) {
          reads++;
          return Completer<Object?>().future;
        },
        supported: true,
      );
      gate.start(() {});
      async.elapse(const Duration(seconds: 30));
      expect(reads, greaterThan(1));
      gate.stop();
    });
  });
}
