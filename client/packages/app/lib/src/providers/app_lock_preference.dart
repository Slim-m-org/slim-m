// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether opening slim-m needs Face ID, a fingerprint, or the device
/// passcode first. Off by default, matching `HighContrastController`'s own
/// reasoning in `display_preferences.dart`: this changes something
/// meaningful about how the app behaves, so nothing changes for an install
/// that has never opened the control.
///
/// This is the one place that also drives the native privacy shield
/// ([AppLockWindowChannel]): every write here, plus [restore] once at
/// bootstrap, tells the platform side too, so `FLAG_SECURE`/the iOS
/// task-switcher cover always agrees with what this preference says, without
/// a caller ever having to remember to call both.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart';

import 'preference_controller.dart';
import 'providers.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

const appLockPreferenceKey = 'slimm.security.app_lock';
const appLockNoticePreferenceKey = 'slimm.security.app_lock_gave_up';

/// The native bridge for the privacy shield. A provider, like
/// `apnsTokenChannelProvider`, so a test can substitute one that records
/// calls instead of touching a real platform channel.
final appLockWindowChannelProvider = Provider<AppLockWindowChannel>(
  (ref) => AppLockWindowChannel(),
);

class AppLockPreferenceController extends StateNotifier<bool>
    implements RestorablePreference {
  AppLockPreferenceController(this._ref) : super(false) {
    _ref.listen<bool>(
      appLockNoScreenLockNoticeProvider,
      (_, next) => unawaited(_saveNotice(_ref, next)),
    );
  }

  final Ref _ref;

  @override
  Future<void> restore() async {
    try {
      final prefs = await _ref.read(preferencesProvider.future);
      state = prefs.getBool(appLockPreferenceKey) ?? false;
      _ref.read(appLockNoScreenLockNoticeProvider.notifier).state =
          prefs.getBool(appLockNoticePreferenceKey) ?? false;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not read the app lock setting; leaving it off',
        error,
        stack,
      );
    }
    await _ref.read(appLockWindowChannelProvider).setPrivacyShield(state);
  }

  Future<void> set(bool enabled) async {
    state = enabled;
    await _ref.read(appLockWindowChannelProvider).setPrivacyShield(enabled);
    final prefs = await _ref.read(preferencesProvider.future);
    await prefs.setBool(appLockPreferenceKey, enabled);
  }
}

final appLockPreferenceProvider =
    StateNotifierProvider<AppLockPreferenceController, bool>(
      AppLockPreferenceController.new,
    );

/// True once the lock turned itself off because the device has no screen lock; kept across launches until dismissed.
final appLockNoScreenLockNoticeProvider = StateProvider<bool>((ref) => false);

Future<void> _saveNotice(Ref ref, bool value) async {
  try {
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setBool(appLockNoticePreferenceKey, value);
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.auth,
      'Could not save the app lock notice',
      error,
      stack,
    );
  }
}
