// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Two device preferences kept apart from message chimes: the soft interface
/// cues (send, receive in view, call join, leave, mute, deafen, ringback) and
/// haptics, so turning sounds off no longer silences touch feedback.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart' show AppHaptics;

import '../../../providers/preference_controller.dart';

const uiSoundsEnabledKey = 'slimm.notifications.ui_sounds_enabled';
const hapticsEnabledKey = 'slimm.notifications.haptics_enabled';

class UiSoundSettingsController extends BoolPreferenceController {
  UiSoundSettingsController()
    : super(storageKey: uiSoundsEnabledKey, fallback: true);
}

/// Mirrors its state into [AppHaptics.enabled], which every haptic call reads.
class HapticsSettingsController extends BoolPreferenceController {
  HapticsSettingsController()
    : super(storageKey: hapticsEnabledKey, fallback: true);

  @override
  bool build() {
    listenSelf((_, enabled) => AppHaptics.enabled = enabled);
    return super.build();
  }
}

final uiSoundSettingsProvider =
    NotifierProvider<UiSoundSettingsController, bool>(
      UiSoundSettingsController.new,
    );

final hapticsSettingsProvider =
    NotifierProvider<HapticsSettingsController, bool>(
      HapticsSettingsController.new,
    );

/// Bumped by the composer after a message was posted, so the sound controller
/// can cue it without the composer owning an audio player.
final messageSentSignalProvider = StateProvider<int>((ref) => 0);
