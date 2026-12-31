// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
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

  VoiceAudioFacts facts({bool offers = true}) => VoiceAudioFacts(
        VoiceAudioFactsHost(
          read: () async => now,
          chain: () => (
            noiseFilter: 'standard',
            echoRemoval: true,
            autoGain: true,
            gate: true,
            thresholdDb: -50.0,
          ),
          volumeAbove100: () => false,
          codecStats: () async => const [],
          micOpen: () => true,
          readings: Stream<InputGateReading>.empty,
          note: (_) {},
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
      expect(f.phoneMic.value, (deviceId: 'a', betterExists: true));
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
      expect(f.phoneMic.value, (deviceId: 'a', betterExists: false));
      expect(phone.phoneMic.value, isNull);
      f.stop();
      phone.stop();
    });
  });

  test('the block is logged again only when a fact changes', () {
    fakeAsync((time) {
      final f = facts()..start();
      time.elapse(kAudioFactsInterval * 3);
      final first = logged.length;
      expect(first, 4);
      now = const AudioSnapshot(inputs: {'b': _good}, inputId: 'b');
      time.elapse(kAudioFactsInterval);
      expect(logged.length, first * 2);
      expect(logged.last, 'audio-facts volume above 100%: no');
      f.stop();
    });
  });
}
