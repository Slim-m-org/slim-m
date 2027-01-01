// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Setting up notifications on Windows pumps the message loop, so a frame can be drawn in the middle of it.
///
/// Seen as a grey window until restart: the frame rebuilt the app root, which watched the tap router while it was still being created.
library;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/push/providers/notification_tap_router.dart';
import 'package:slimm_app/src/push/providers/push_channel_providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_platform/platform.dart';

/// `initialize` runs [frame] before returning, as the native call does when it pumps.
class _PumpingPlugin implements FlutterLocalNotificationsPlugin {
  late VoidCallback frame;
  var initialized = 0;

  @override
  Future<bool?> initialize(
    InitializationSettings initializationSettings, {
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
    onDidReceiveBackgroundNotificationResponse,
  }) async {
    initialized++;
    frame();
    return true;
  }

  @override
  Future<NotificationAppLaunchDetails?>
  getNotificationAppLaunchDetails() async => const NotificationAppLaunchDetails(
    true,
    notificationResponse: NotificationResponse(
      notificationResponseType: NotificationResponseType.selectedNotification,
      payload: '{"c":"abc"}',
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  setUp(LocalNotifications.resetLaunchPayloadTakenForTest);

  testWidgets(
    'a frame during notification setup finds nothing half built, and the launching tap still opens',
    (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, __) => const SizedBox()),
          GoRoute(
            path: Routes.channelPattern,
            builder: (_, __) => const SizedBox(),
          ),
        ],
      );
      final plugin = _PumpingPlugin();
      final container = ProviderContainer(
        overrides: [
          routerProvider.overrideWithValue(router),
          localNotificationsProvider.overrideWithValue(
            LocalNotifications(
              plugin: plugin,
              isAndroid: false,
              isLinux: false,
              isWindows: true,
              windowsIconPath: 'icon.ico',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final errors = <Object>[];
      var duringBuild = false;
      plugin.frame = () {
        duringBuild = tester.binding.buildOwner!.debugBuilding;
        try {
          container.read(notificationTapRouterProvider);
        } catch (error) {
          errors.add(error);
        }
      };

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, ref, __) {
              ref.watch(notificationTapRouterProvider);
              return MaterialApp.router(routerConfig: router);
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();

      expect(plugin.initialized, 1);
      expect(errors, isEmpty);
      expect(duringBuild, isFalse);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        Routes.channel('abc', openChat: true),
      );
    },
  );
}
