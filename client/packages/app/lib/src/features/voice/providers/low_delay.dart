// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether calls trade a little sound quality for less delay; off unless turned on here.
/// What it changes is in docs/voice-input-gate.md, under "Low delay".
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/providers.dart';
import 'voice_controller.dart';

const lowDelayKey = 'slimm.voice.low_delay';

/// The persisted choice, for `VoiceInputSettings.restoreLowDelay`.
Future<bool> loadLowDelay(Ref ref) async {
  final prefs = await ref.read(preferencesProvider.future);
  return prefs.getBool(lowDelayKey) ?? false;
}

class LowDelayController extends StateNotifier<bool> {
  LowDelayController(this._ref) : super(false) {
    _load();
  }

  final Ref _ref;

  Future<void> _load() async {
    final loaded = await loadLowDelay(_ref);
    if (mounted) state = loaded;
  }

  /// Persists the choice and applies it to a call in progress.
  Future<void> set(bool on) async {
    state = on;
    final prefs = await _ref.read(preferencesProvider.future);
    await prefs.setBool(lowDelayKey, on);
    await _ref.read(voiceControllerProvider.notifier).input.setLowDelay(on);
  }
}

final lowDelayProvider = StateNotifierProvider<LowDelayController, bool>(
  LowDelayController.new,
);
