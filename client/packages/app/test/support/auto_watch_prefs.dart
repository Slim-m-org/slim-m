// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Stored settings for a test about watched streams, which start unwatched by default.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';

/// Starts the test with both "watch automatically" switches as given, shares on by default.
void autoWatchPrefs({bool shares = true, bool cameras = true}) =>
    SharedPreferences.setMockInitialValues({
      'slimm.voice.auto_watch_shares': shares,
      'slimm.voice.auto_watch_cameras': cameras,
    });

/// Waits for the stored voice settings to reach [container], so a call joined next sees them.
Future<void> loadVoiceSettings(
  WidgetTester tester,
  ProviderContainer container,
) async {
  container.listen(voiceSettingsControllerProvider, (_, _) {});
  await tester.runAsync(() => container.read(preferencesProvider.future));
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}
