// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a debug report says about a Studio microphone: the mode, never the person's own filters under it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/audio_device_switching.dart';
import 'package:slimm_rtc/src/voice_input_gate.dart';

import 'support/session_fakes.dart';

void main() {
  test('the report names Studio, and the gate it turned off', () {
    final gate = VoiceInputGate(
      VoiceInputGateHost(
        refresh: () {},
        diag: (_, {level = LogLevel.info}) {},
        reopenCapture: (_) async {},
      ),
      gate: InputGateMonitor(invoke: (_, [__]) async => null, supported: true),
      mic: CountingMic(),
      switching: AudioDeviceSwitching(
        NoDevices(),
        platform: () => lk.PlatformType.linux,
      ),
    );
    addTearDown(gate.dispose);
    gate.setStrongNoiseSuppression(true, strongest: true);
    expect((gate.noiseFilter, gate.gateOn), ('strongest', true));

    gate.setStudio(true);
    expect((gate.noiseFilter, gate.gateOn), ('studio', false));

    gate.setStudio(false);
    expect((gate.noiseFilter, gate.gateOn), ('strongest', true));
  });
}
