// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Files Linux banners under our own app name instead of the pubspec's `slimm_app`.
library;

// ignore_for_file: implementation_imports, invalid_use_of_visible_for_testing_member

import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show FlutterLocalNotificationsPlatform;
import 'package:flutter_local_notifications_linux/src/flutter_local_notifications.dart';
import 'package:flutter_local_notifications_linux/src/notifications_manager.dart';
import 'package:flutter_local_notifications_linux/src/platform_info.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// The plugin reads `app_name` from the bundle's version.json, which is the pubspec name.
class NamedLinuxPlatformInfo extends LinuxPlatformInfo {
  NamedLinuxPlatformInfo(this.appName);

  final String appName;

  @override
  Future<LinuxPlatformInfoData> getAll() async {
    final data = await super.getAll();
    return LinuxPlatformInfoData(
      appName: appName,
      assetsPath: data.assetsPath,
      runtimePath: data.runtimePath,
    );
  }
}

/// Only replaces the plugin Flutter registered on a real Linux build, so a test's mocked channel stays.
void registerLinuxNotificationIdentity(String appName) {
  if (!_linuxPluginRegistered()) return;
  FlutterLocalNotificationsPlatform.instance =
      LinuxFlutterLocalNotificationsPlugin.private(
    LinuxNotificationManager.private(
      platformInfo: NamedLinuxPlatformInfo(appName),
    ),
  );
}

bool _linuxPluginRegistered() {
  try {
    return FlutterLocalNotificationsPlatform.instance
        is LinuxFlutterLocalNotificationsPlugin;
  } on Error catch (error, stack) {
    // The instance is a late field, unset until Flutter registers a plugin.
    AppLog.swallowed(
        LogTag.platform, 'No notification plugin registered', error, stack);
    return false;
  }
}
