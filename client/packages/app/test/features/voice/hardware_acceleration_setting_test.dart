// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Hardware acceleration defaults to auto and survives a restart.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_rtc/rtc.dart' show HardwareAcceleration;

import 'voice_settings_screen_harness.dart';

Future<ProviderContainer> _boot(Map<String, Object> initial) async {
  SharedPreferences.setMockInitialValues(initial);
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      preferencesProvider.overrideWith((ref) async => prefs),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: FakeSettingsSession()),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(preferencesProvider.future);
  return container;
}

void main() {
  test('defaults to auto', () async {
    final c = await _boot({});
    expect(
      c.read(voiceSettingsControllerProvider).hardwareAcceleration,
      HardwareAcceleration.auto,
    );
  });

  test('off is saved and read back', () async {
    final c = await _boot({});
    await c
        .read(voiceSettingsControllerProvider.notifier)
        .setHardwareAcceleration(HardwareAcceleration.off);
    final prefs = await c.read(preferencesProvider.future);
    expect(prefs.getString(VoiceSettingKeys.hardwareAcceleration), 'off');

    final again = await _boot({VoiceSettingKeys.hardwareAcceleration: 'off'});
    again.read(voiceSettingsControllerProvider);
    await Future<void>.delayed(Duration.zero);
    expect(
      again.read(voiceSettingsControllerProvider).hardwareAcceleration,
      HardwareAcceleration.off,
    );
  });
}
