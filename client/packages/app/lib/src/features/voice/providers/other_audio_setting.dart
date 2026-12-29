// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a voice channel on a phone ducks other apps' audio instead of
/// stopping it: a local preference with no server truth.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart' show isAndroidHost, isIOSHost;

import '../../../providers/providers.dart';
import '../../../providers/preference_controller.dart';

const letOtherAudioPlayKey = 'slimm.voice.let_other_audio_play';

/// Whether this host has a phone's shared audio session; a test overrides it.
final otherAudioSettingAvailableProvider = Provider<bool>(
  (ref) => isIOSHost || isAndroidHost,
);

/// The saved choice, read once the preferences are open so a join never races the load.
Future<bool> loadLetOtherAudioPlay(Ref ref) async {
  if (!ref.read(otherAudioSettingAvailableProvider)) return true;
  final prefs = await ref.read(preferencesProvider.future);
  return prefs.getBool(letOtherAudioPlayKey) ?? true;
}

class LetOtherAudioPlayController extends BoolPreferenceController {
  LetOtherAudioPlayController()
    : super(storageKey: letOtherAudioPlayKey, fallback: true);
}

final letOtherAudioPlayProvider =
    NotifierProvider<LetOtherAudioPlayController, bool>(
      LetOtherAudioPlayController.new,
    );
