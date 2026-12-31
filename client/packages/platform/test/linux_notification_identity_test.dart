// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Linux banners are filed under "slim-m", not the pubspec name the plugin reads.
library;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_local_notifications_linux/src/flutter_local_notifications.dart'
    as linux;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart' show LocalNotifications;
import 'package:slimm_platform/src/linux_notification_identity_io.dart';

class _TestChannelPlugin extends FlutterLocalNotificationsPlatform {}

void main() {
  test('the platform info reports our app name whatever version.json says',
      () async {
    final data = await NamedLinuxPlatformInfo('slim-m').getAll();

    expect(data.appName, 'slim-m');
  });

  test('registering leaves a non-Linux plugin (a test channel) alone', () {
    final registered = _TestChannelPlugin();
    FlutterLocalNotificationsPlatform.instance = registered;

    registerLinuxNotificationIdentity('slim-m');

    expect(FlutterLocalNotificationsPlatform.instance, same(registered));
  });

  test('registering swaps the registered Linux plugin for a named one', () {
    linux.LinuxFlutterLocalNotificationsPlugin.registerWith();
    final registered = FlutterLocalNotificationsPlatform.instance;

    registerLinuxNotificationIdentity('slim-m');

    expect(FlutterLocalNotificationsPlatform.instance,
        isA<linux.LinuxFlutterLocalNotificationsPlugin>());
    expect(FlutterLocalNotificationsPlatform.instance, isNot(same(registered)));
  });

  test('naming the notifications at startup swaps the Linux plugin too', () {
    linux.LinuxFlutterLocalNotificationsPlugin.registerWith();
    final registered = FlutterLocalNotificationsPlatform.instance;

    LocalNotifications.nameLinuxNotifications();

    expect(FlutterLocalNotificationsPlatform.instance, isNot(same(registered)));
  });
}
