// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Automatic sensitivity remembers where it put the line, so a call and the
/// settings meter start from the same place; a manual line is never touched.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/dead_voice_session.dart';

class _GateSession extends DeadVoiceSession {
  final lines = StreamController<double>.broadcast();

  @override
  Stream<double> get autoInputThresholds => lines.stream;
}

Future<(ProviderContainer, _GateSession)> _boot({required bool auto}) async {
  SharedPreferences.setMockInitialValues({
    'slimm.voice.input_threshold_auto': auto,
    'slimm.voice.input_threshold_db': -50.0,
  });
  final session = _GateSession();
  addTearDown(session.lines.close);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: session),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.read(voiceSettingsControllerProvider);
  container.listen(autoInputThresholdProvider, (_, _) {});
  await container.read(preferencesProvider.future);
  await Future<void>.delayed(const Duration(milliseconds: 20));
  return (container, session);
}

void main() {
  test(
    'the line a call learns is what the next start and the meter use',
    () async {
      final (container, session) = await _boot(auto: true);
      expect(
        container.read(voiceSettingsControllerProvider).inputThresholdAuto,
        isTrue,
      );

      session.lines.add(-47.2);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(
        container.read(voiceSettingsControllerProvider).inputThresholdDb,
        closeTo(-47.2, 0.01),
      );
    },
  );

  test('a move under half a decibel is not worth remembering', () async {
    final (container, session) = await _boot(auto: true);
    session.lines.add(-49.8);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      container.read(voiceSettingsControllerProvider).inputThresholdDb,
      -50,
    );
  });

  test('a manual line is never overwritten by the estimator', () async {
    final (container, session) = await _boot(auto: false);
    session.lines.add(-41.0);
    await container
        .read(voiceSettingsControllerProvider.notifier)
        .rememberLearnedThreshold(-41.0);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      container.read(voiceSettingsControllerProvider).inputThresholdDb,
      -50,
    );
  });
}
