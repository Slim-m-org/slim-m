// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The preferences bootstrap restores before the first frame, and the guard
/// that keeps one of them from stranding the splash.
///
/// A preferences file that is truncated or corrupt (a power loss or a full
/// disk mid-write) makes every read of it throw. A restore that throws used to
/// reject the whole bootstrap, which nothing caught, so the app sat on
/// "Loading preferences" with nothing the person could do but delete the file
/// by hand. Each restore now falls back to its controller's default and says
/// so in the debug log.
library;

import 'dart:async';

import '../features/canvas/providers/canvas_tools_hidden.dart';
import '../features/settings/providers/my_themes.dart';
import '../features/settings/providers/theme_selection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'app_lock_preference.dart';
import '../features/accounts/providers/account_server_moves.dart'
    show carryMovedSpacePreferences;
import '../features/messages/providers/attachment_preview_quality.dart';
import '../desktop/providers/close_to_tray_preference.dart';
import '../desktop/providers/desktop_splash_preference.dart';
import '../features/settings/providers/display_density.dart';
import '../features/settings/providers/display_preferences.dart';
import '../features/messages/providers/image_cache_preference.dart';
import '../features/messages/providers/media_preferences.dart';
import '../features/messages/providers/message_page_size.dart';
import '../diagnostics/voice_choices_log.dart';
import 'auto_update_preference.dart';
import '../features/settings/providers/notification_sound_settings.dart';
import '../features/settings/providers/ui_sound_settings.dart';
import '../features/modules/providers/module_sound_settings.dart';
import '../features/modules/providers/module_display_settings.dart';
import '../desktop/providers/desktop_message_text_settings.dart';
import '../features/messages/providers/reply_mention_preference.dart';
import '../features/messages/providers/video_volume.dart';
import '../features/voice/providers/soundboard_settings.dart';
import '../features/voice/providers/other_audio_setting.dart';
import 'preference_controller.dart';
import 'recent_colours.dart';
import 'providers.dart';
import '../features/channels/providers/dm_list.dart';
import '../features/channels/providers/rail_width_preference.dart';
import '../features/voice/providers/voice_controller.dart';
import '../features/voice/providers/voice_flags.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

/// Runs [restore], and on any failure records it and carries on: [name]'s
/// controller keeps its default, which is always a usable answer.
Future<void> restoreOrDefault(
  ProviderContainer container,
  String name,
  Future<void> restore,
) async {
  try {
    await restore;
  } catch (error, stack) {
    AppLog.warning(
      LogTag.data,
      'Could not restore the saved $name setting; using the default',
      error: error,
      stack: stack,
    );
  }
}

/// Every controller that restores itself at startup. A new preference
/// controller is added here or `startup_restore_registry_test.dart` fails.
final Map<String, RestorablePreference Function(ProviderContainer)>
restorablePreferences = {
  'theme': (c) => c.read(themeSelectionProvider.notifier),
  'my themes': (c) => c.read(myThemesProvider.notifier),
  'recent colours': (c) => c.read(recentColoursProvider.notifier),
  'canvas tools hidden': (c) => c.read(canvasToolsHiddenProvider.notifier),
  'space default theme': (c) => c.read(spaceDefaultSlotProvider.notifier),
  'time format': (c) => c.read(timeFormatControllerProvider.notifier),
  'motion': (c) => c.read(motionPreferenceControllerProvider.notifier),
  'high contrast': (c) => c.read(highContrastControllerProvider.notifier),
  'image cache limit': (c) =>
      c.read(imageCacheLimitControllerProvider.notifier),
  'attachment preview quality': (c) =>
      c.read(attachmentPreviewQualityControllerProvider.notifier),
  'media auto download': (c) =>
      c.read(mediaAutoDownloadControllerProvider.notifier),
  'gif autoplay': (c) => c.read(gifAutoplayControllerProvider.notifier),
  'link previews': (c) => c.read(linkPreviewDisplayControllerProvider.notifier),
  'video volume': (c) => c.read(videoVolumeProvider.notifier),
  'message page size': (c) =>
      c.read(messagePageSizeControllerProvider.notifier),
  'message density': (c) => c.read(messageDensityControllerProvider.notifier),
  'group spacing': (c) => c.read(groupSpacingControllerProvider.notifier),
  'continuation marker': (c) =>
      c.read(continuationMarkerControllerProvider.notifier),
  'reaction size': (c) => c.read(reactionSizeControllerProvider.notifier),
  'ui scale': (c) => c.read(uiScaleControllerProvider.notifier),
  'direct messages shown': (c) => c.read(railDmRowsControllerProvider.notifier),
  'app lock': (c) => c.read(appLockPreferenceProvider.notifier),
  'rail width': (c) => c.read(railWidthControllerProvider.notifier),
  'close to tray': (c) => c.read(closeToTrayProvider.notifier),
  'automatic updates': (c) => c.read(autoUpdateProvider.notifier),
  'message sounds': (c) => c.read(messageSoundSettingsProvider.notifier),
  'interface sounds': (c) => c.read(uiSoundSettingsProvider.notifier),
  'haptics': (c) => c.read(hapticsSettingsProvider.notifier),
  'module sound': (c) => c.read(moduleSoundSettingsProvider.notifier),
  'desktop message text': (c) => c.read(desktopMessageTextProvider.notifier),
  'reply mention': (c) => c.read(replyMentionProvider.notifier),
  'soundboard sounds': (c) => c.read(soundboardSoundsProvider.notifier),
  'other audio': (c) => c.read(letOtherAudioPlayProvider.notifier),
  'member badges': (c) => c.read(personalMemberBadgesProvider.notifier),
  'profile sections': (c) => c.read(personalProfileSectionsProvider.notifier),
};

/// Re-reads the shared appearance and behaviour preferences into a container
/// built earlier, so an account shown after a switch matches what was just
/// changed in the one before it. Leaves the voice preferences alone: a call
/// may be running there.
Future<void> resyncSharedPreferences(ProviderContainer container) {
  return Future.wait([
    for (final entry in restorablePreferences.entries)
      restoreOrDefault(container, entry.key, entry.value(container).restore()),
  ]);
}

/// Re-reads the device-wide voice preferences into a container that has not loaded them.
///
/// In a call a restore would change a live one, so it waits for the call to end instead.
Future<void> resyncVoiceDevicePreferences(ProviderContainer container) async {
  if (_inCall(container.read(voiceFlagsProvider))) {
    _resyncAfterCall(container);
    return;
  }
  final voice = container.read(voiceControllerProvider.notifier);
  await Future.wait([
    for (final entry in _voiceDeviceRestores(voice).entries)
      restoreOrDefault(container, entry.key, entry.value),
  ]);
}

bool _inCall(VoiceFlags flags) =>
    flags.state == VoiceSessionState.connected ||
    flags.rejoining ||
    flags.joining ||
    flags.channelId != null;

final _waitingForCall = Expando<ProviderSubscription<VoiceFlags>>();

void _resyncAfterCall(ProviderContainer container) {
  if (_waitingForCall[container] != null) return;
  _waitingForCall[container] = container.listen<VoiceFlags>(
    voiceFlagsProvider,
    (_, flags) {
      if (_inCall(flags)) return;
      _waitingForCall[container]?.close();
      _waitingForCall[container] = null;
      unawaited(resyncVoiceDevicePreferences(container));
    },
  );
}

/// Starts the voice restores that startup and an account switch both run.
Map<String, Future<void>> _voiceDeviceRestores(VoiceController voice) => {
  'camera on join': voice.restoreCameraPreference(),
  'voice activity sensitivity': voice.input.restoreVoiceActivitySensitivity(),
  'input threshold': voice.input.restoreInputThreshold().then(
    (_) => voice.input.restoreInputThresholdAuto(),
  ),
  'even out loud sounds': voice.input.restoreEvenOutLoudSounds(),
  'noise suppression': voice.input.restoreNoiseSuppression(),
  'voice processing': voice.input.restoreVoiceProcessing(),
  'video quality': voice.input.restoreVideoQuality(),
  'push to talk': voice.input.restorePushToTalkPreference(),
  'audio devices': voice.devices.restoreAudioDevicePreferences(),
  'mic fallback': voice.devices.restoreMicFallback(),
  'speaker route': voice.devices.restoreSpeakerPreference(),
};

/// Restores every preference bootstrap needs, concurrently off the one cached
/// preferences future, each degrading on its own.
Future<void> restoreStartupPreferences(ProviderContainer container) async {
  await _carryMovedPreferences(container);
  final voice = container.read(voiceControllerProvider.notifier);
  final restores = <String, Future<void>>{
    for (final entry in restorablePreferences.entries)
      entry.key: entry.value(container).restore(),
    ..._voiceDeviceRestores(voice),
    'participant volumes': voice.volumes.restoreParticipantVolumes(),
  };
  await Future.wait([
    for (final entry in restores.entries)
      restoreOrDefault(container, entry.key, entry.value),
  ]);
  await _logSavedVoiceChoices(container);
}

/// Settings kept per Space follow a server that moved, before any restore reads them.
Future<void> _carryMovedPreferences(ProviderContainer container) async {
  try {
    await carryMovedSpacePreferences(
      await container.read(preferencesProvider.future),
    );
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.data,
      'Could not carry settings over to a moved server; they start from the defaults',
      error,
      stack,
    );
  }
}

Future<void> _logSavedVoiceChoices(ProviderContainer container) async {
  try {
    logSavedVoiceChoices(await container.read(preferencesProvider.future));
  } on Object catch (error, stack) {
    AppLog.debug(
      LogTag.data,
      'Could not log the saved voice choices',
      error: error,
      stack: stack,
    );
  }
}

/// Restores the splash preference and answers its duration, or the default one
/// when the preference cannot be read.
Future<Duration> restoreSplashFloor(
  ProviderContainer container,
  Duration Function(ProviderContainer container) floorFor,
) async {
  await restoreOrDefault(
    container,
    'splash duration',
    container.read(splashDurationControllerProvider.notifier).restore(),
  );
  return floorFor(container);
}

/// Runs a bootstrap step that may fail without the app being unable to start,
/// recording the failure instead of letting it escape: whatever did start is
/// what the app opens with, and the splash is never left up for good.
Future<void> runStartupStep(
  ProviderContainer container,
  String name,
  Future<void> Function() step,
) async {
  try {
    await step();
  } catch (error, stack) {
    AppLog.warning(
      LogTag.data,
      'Startup step "$name" failed; opening the app anyway',
      error: error,
      stack: stack,
    );
  }
}
