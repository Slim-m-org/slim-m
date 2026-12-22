// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opens Android's own notification settings page for slim-m.
///
/// iOS has no such call here: it opens `app-settings:` through the URL launcher.
library;

import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'host_platform.dart';

const _channelName = 'top.npcserver.slimm/notification_settings';

/// A no-op wherever nothing answers this channel, so a caller never checks the platform.
class NotificationSettingsChannel {
  /// [supported] says whether this host has a native handler; only Android does.
  NotificationSettingsChannel({MethodChannel? channel, bool? supported})
      : _channel = channel ?? const MethodChannel(_channelName),
        _supported = supported ?? isAndroidHost;

  final MethodChannel _channel;
  final bool _supported;

  /// Whether the page opened.
  Future<bool> open() async {
    if (!_supported) return false;
    try {
      return await _channel.invokeMethod<bool>('open') ?? false;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'Could not open the notification settings',
        error,
        stack,
      );
      return false;
    }
  }
}
