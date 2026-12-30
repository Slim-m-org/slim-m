// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a direct message, mention, group message or error chimes at all.
///
/// A pure local device preference with no server truth, the same shape
/// `voice_settings_controller.dart`'s `VoiceSettingsState` already documents
/// for join/leave and call-ring sounds - those stay there, beside the call
/// preferences they belong to, while this one lives in Personal >
/// Notifications beside the push registration status it is the in-app
/// counterpart of.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/preference_controller.dart';

const messageSoundsEnabledKey = 'slimm.notifications.message_sounds_enabled';

class MessageSoundSettingsController extends BoolPreferenceController {
  MessageSoundSettingsController()
    : super(storageKey: messageSoundsEnabledKey, fallback: true);
}

final messageSoundSettingsProvider =
    NotifierProvider<MessageSoundSettingsController, bool>(
      MessageSoundSettingsController.new,
    );
