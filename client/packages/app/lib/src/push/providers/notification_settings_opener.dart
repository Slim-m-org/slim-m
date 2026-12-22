// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opens the system page where slim-m's notifications are switched on.
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart' show NotificationSettingsChannel;

import '../../features/voice/providers/mic_failure_advice.dart'
    show openMicSettings;

/// Whether this host has a settings page to send someone to.
bool get canOpenNotificationSettings =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Replaceable in tests; true when the page opened.
final notificationSettingsOpenerProvider = Provider<Future<bool> Function()>((
  ref,
) {
  final channel = NotificationSettingsChannel();
  return () => openMicSettings(
    Uri.parse('app-settings:'),
    launcher: defaultTargetPlatform == TargetPlatform.iOS
        ? null
        : (_) => channel.open(),
  );
});
