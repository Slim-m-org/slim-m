// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/src/audio_facts.dart';
import 'package:slimm_rtc/src/audio_facts_reader.dart';
import 'package:slimm_rtc/src/input_gate.dart';
import 'package:slimm_rtc/src/voice_audio_facts.dart';

const _low = DeviceFacts(rate: 16000, kind: AudioKind.bluetooth);
const _good = DeviceFacts(rate: 48000, kind: AudioKind.usb);

void main() {
  late AudioSnapshot now;
  late List<String> logged;

  VoiceAudioFacts facts({
    bool offers = true,
    Stream<InputGateReading> Function()? readings,
    List<String>? noted,
    Future<AudioSnapshot> Function()? read,
  }) =>
      VoiceAudioFacts(
        VoiceAudioFactsHost(
          followDevices: ({required on}) {},
          read: read ?? () async => now,
          chain: () => (
            noiseFilter: 'standard',
            echoRemoval: true,
            autoGain: true,
            gate: true,
            thresholdDb: -50.0,
          ),
          volumeAbove100: () => false,
          codecStats: () async => const [],
          redAsked: () => false,
          micOpen: () => true,
          readings: readings ?? Stream<InputGateReading>.empty,
          note: (lines) => noted
            ?..clear()
            ..addAll(lines),
          diag: (line, {level = LogLevel.info}) => logged.add(line),
          offersNotice: offers,
          phoneMic: ValueNotifier<PhoneMic?>(null),
        ),
      );

  setUp(() {
    logged = [];
    now = const AudioSnapshot(
        inputs: {'a': _low, 'b': _good}, inputId: 'a', inputPicked: true);
  });

  test('phone quality is said after it is seen twice, with a better mic', () {
    fakeAsync((time) {
      final f = facts()..start();
      time.flushMicrotasks();
      expect(f.phoneMic.value, isNull);
      time.elapse(kAudioFactsInterval);
      expect(
          f.phoneMic.value, (deviceId: 'a', betterExists: true, headset: true));
      now = const AudioSnapshot(inputs: {'a': _low, 'b': _good}, inputId: 'b');
      time.elapse(kAudioFactsInterval);
      expect(f.phoneMic.value, isNull);
      f.stop();
    });
  });

  test('no better mic is said as such, and phones are never told', () {
    fakeAsync((time) {
      now = const AudioSnapshot(inputs: {'a': _low}, inputId: 'a');
      final f = facts()..start();
      final phone = facts(offers: false)..start();
      time.elapse(kAudioFactsInterval);
      expect(f.phoneMic.value,
          (deviceId: 'a', betterExists: false, headset: true));
      expect(phone.phoneMic.value, isNull);
      f.stop();
      phone.stop();
    });
  });

  test('only the line that changed is logged again', () {
    fakeAsync((time) {
      final f = facts()..start();
      time.elapse(kAudioFactsInterval * 3);
      final first = logged.length;
      expect(first, 4);
      now = const AudioSnapshot(inputs: {'b': _good}, inputId: 'b');
      time.elapse(kAudioFactsInterval);
      expect(logged.sublist(first), [
        'audio-facts mic: kind=usb rate=48000 channels=unknown system default'
      ]);
      f.stop();
    });
  });

  test('a bluetooth mic of unknown rate is not offered as the better one', () {
    fakeAsync((time) {
      now = const AudioSnapshot(inputs: {
        'a': _low,
        'bt': DeviceFacts(kind: AudioKind.bluetooth),
      }, inputId: 'a');
      final f = facts()..start();
      time.elapse(kAudioFactsInterval);
      expect(f.phoneMic.value?.betterExists, isFalse);
      f.stop();
    });
  });

  test('a phone marks no microphone at all', () async {
    expect(await facts(offers: false).phoneQualityInputs(), isEmpty);
    expect(await facts().phoneQualityInputs(), {'a'});
  });

  test('the report says how long the gate was closed with the mic open', () {
    fakeAsync((time) {
      final gate = StreamController<InputGateReading>.broadcast();
      final noted = <String>[];
      final f = facts(readings: () => gate.stream, noted: noted)..start();
      for (final voice in [true, false, false, false]) {
        gate.add(InputGateReading(levelDb: -40, voice: voice));
      }
      time.elapse(kAudioFactsInterval);
      expect(noted.last, 'audio-facts gate closed 75% of open-mic time');
      f.stop();
      expect(logged.last, 'audio-facts gate closed 75% of open-mic time');
    });
  });

  test('a device that never answers is asked once, not every five seconds', () {
    fakeAsync((time) {
      var asked = 0;
      final f = facts(read: () {
        asked++;
        return Completer<AudioSnapshot>().future;
      })
        ..start();
      time.elapse(kAudioFactsInterval * 5);
      expect(asked, 1);
      // The next call is not held up by it.
      f
        ..stop()
        ..start();
      time.flushMicrotasks();
      expect(asked, 2);
      f.stop();
    });
  });

  test('an answer asked for in the last call says nothing about this one', () {
    fakeAsync((time) {
      final late = Completer<AudioSnapshot>();
      var asked = 0;
      final noted = <String>[];
      final f = facts(
        noted: noted,
        read: () =>
            ++asked == 1 ? late.future : Completer<AudioSnapshot>().future,
      )..start();
      time.flushMicrotasks();
      f
        ..stop()
        ..start();
      late.complete(now);
      time.flushMicrotasks();
      expect(noted, isEmpty);
      f.stop();
    });
  });
}
