// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a voice channel on a phone ducks other apps' audio instead of
/// stopping it: a local preference with no server truth.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart' show isAndroidHost, isIOSHost;

import '../../../providers/providers.dart';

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

class LetOtherAudioPlayController extends Notifier<bool> {
  var _disposed = false;

  @override
  bool build() {
    ref.onDispose(() => _disposed = true);
    final loaded = ref.read(preferencesProvider).valueOrNull;
    if (loaded == null) _load();
    return loaded?.getBool(letOtherAudioPlayKey) ?? true;
  }

  Future<void> _load() async {
    final prefs = await ref.read(preferencesProvider.future);
    if (_disposed) return;
    state = prefs.getBool(letOtherAudioPlayKey) ?? true;
  }

  Future<void> set(bool enabled) async {
    state = enabled;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setBool(letOtherAudioPlayKey, enabled);
  }
}

final letOtherAudioPlayProvider =
    NotifierProvider<LetOtherAudioPlayController, bool>(
      LetOtherAudioPlayController.new,
    );
