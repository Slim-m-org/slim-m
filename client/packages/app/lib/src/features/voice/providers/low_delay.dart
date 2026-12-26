// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether calls trade a little sound quality for less delay; off unless turned on here.
/// What it changes is in docs/voice-input-gate.md, under "Low delay".
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/providers.dart';
import 'voice_controller.dart';

const lowDelayKey = 'slimm.voice.low_delay';

/// The persisted choice, for `VoiceInputSettings.restoreLowDelay`.
Future<bool> loadLowDelay(Ref ref) async {
  final prefs = await ref.read(preferencesProvider.future);
  return prefs.getBool(lowDelayKey) ?? false;
}

class LowDelayController extends Notifier<bool> {
  @override
  bool build() {
    unawaited(_load());
    return false;
  }

  Future<void> _load() async {
    try {
      state = await loadLowDelay(ref);
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not read the low delay setting; keeping it off',
        error,
        stack,
      );
    }
  }

  /// Persists the choice and applies it to a call in progress.
  Future<void> set(bool on) async {
    state = on;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setBool(lowDelayKey, on);
    await ref.read(voiceControllerProvider.notifier).input.setLowDelay(on);
  }
}

final lowDelayProvider = NotifierProvider<LowDelayController, bool>(
  LowDelayController.new,
);
