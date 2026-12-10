// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The hardware video encoder this device found silent, remembered per app
/// version so a release that fixed the encoder gets one new try.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart'
    show SharedPreferences;

import 'voice_settings_storage.dart';

/// The encoder name on show to the settings row; null when none is distrusted.
final distrustedEncoderProvider = StateProvider<String?>((ref) => null);

/// Reads the stored encoder, dropping it when [appVersion] is not the one that saw it fail.
String? loadEncoderVerdict(SharedPreferences prefs, String appVersion) {
  final name = prefs.getString(VoiceSettingKeys.distrustedEncoder);
  if (name == null) return null;
  if (prefs.getString(VoiceSettingKeys.distrustedEncoderVersion) ==
      appVersion) {
    return name;
  }
  clearEncoderVerdict(prefs);
  return null;
}

Future<void> saveEncoderVerdict(
  SharedPreferences prefs,
  String name,
  String appVersion,
) async {
  await prefs.setString(VoiceSettingKeys.distrustedEncoder, name);
  await prefs.setString(VoiceSettingKeys.distrustedEncoderVersion, appVersion);
}

Future<void> clearEncoderVerdict(SharedPreferences prefs) async {
  await prefs.remove(VoiceSettingKeys.distrustedEncoder);
  await prefs.remove(VoiceSettingKeys.distrustedEncoderVersion);
}
