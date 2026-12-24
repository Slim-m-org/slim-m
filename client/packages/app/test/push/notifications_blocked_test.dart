// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone whose notifications are blocked says so, offers the way out, and
/// does not claim a test notification was sent.
library;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/settings/widgets/personal_status_sections.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/push/providers/notification_settings_opener.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

class _Blocked extends PushController {
  _Blocked(super.ref, this._status) {
    state = _status;
  }

  final PushStatus _status;

  void become(PushStatus next) => state = next;

  @override
  Future<void> register() async {}
}

class _Notifications implements LocalNotifications {
  int shown = 0;
  bool? enabled;

  @override
  Future<bool?> notificationsEnabled() async => enabled;

  @override
  Future<void> show(
    String text, {
    required LocalAlertChannel channel,
    String? title,
    String? payload,
    int? id,
    bool quiet = false,
  }) async => shown++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<(ProviderContainer, _Notifications, List<int>)> _pump(
  WidgetTester tester, {
  bool opens = true,
  PushStatus status = PushStatus.registeredNotificationsBlocked,
  bool? osEnabled,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  tester.view.physicalSize = const Size(1000, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final notifications = _Notifications()..enabled = osEnabled;
  final opened = <int>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      localNotificationsProvider.overrideWithValue(notifications),
      pushControllerProvider.overrideWith((ref) => _Blocked(ref, status)),
      notificationSettingsOpenerProvider.overrideWithValue(() async {
        opened.add(1);
        return opens;
      }),
    ],
  )..read(preferencesProvider);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotificationsSection(hasPushChannel: true),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  debugDefaultTargetPlatformOverride = null;
  return (container, notifications, opened);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the banner names the block and opens the system settings', (
    tester,
  ) async {
    final (_, _, opened) = await _pump(tester);

    expect(
      find.text('Notifications are blocked in system settings'),
      findsOneWidget,
    );
    await tester.tap(find.text('Open settings'));
    await tester.pump();

    expect(opened, hasLength(1));
  });

  testWidgets('a settings page that would not open says so', (tester) async {
    await _pump(tester, opens: false);
    expect(find.text('Could not open settings.'), findsNothing);

    await tester.tap(find.text('Open settings'));
    await tester.pump();

    expect(find.text('Could not open settings.'), findsOneWidget);
  });

  testWidgets('Send test says it is blocked and shows nothing', (tester) async {
    final (container, notifications, _) = await _pump(tester);

    await tester.ensureVisible(find.text('Send test'));
    await tester.tap(find.text('Send test'));
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Notifications are blocked for slim-m in system settings.'),
      findsOneWidget,
    );
    expect(notifications.shown, 0);
    expect(container.read(toastsProvider), isEmpty);
  });

  testWidgets('Send test reads the OS when the push status hides the block', (
    tester,
  ) async {
    final (container, notifications, _) = await _pump(
      tester,
      status: PushStatus.registrationFailed,
      osEnabled: false,
    );

    await tester.ensureVisible(find.text('Send test'));
    await tester.tap(find.text('Send test'));
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Notifications are blocked for slim-m in system settings.'),
      findsOneWidget,
    );
    expect(notifications.shown, 0);
    expect(container.read(toastsProvider), isEmpty);
  });

  group('once the person unblocks them, the error goes by itself', () {
    final sentence = find.text(
      'Notifications are blocked for slim-m in system settings.',
    );

    Future<void> sendTest(WidgetTester tester) async {
      await tester.ensureVisible(find.text('Send test'));
      await tester.tap(find.text('Send test'));
      await tester.pump();
      await tester.pump();
      expect(sentence, findsOneWidget);
    }

    Future<void> comeBack(WidgetTester tester) async {
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump();
    }

    testWidgets('with the push status', (tester) async {
      final (container, _, _) = await _pump(tester);
      await sendTest(tester);

      (container.read(pushControllerProvider.notifier) as _Blocked).become(
        PushStatus.registered,
      );
      await tester.pump();
      await tester.pump();

      expect(sentence, findsNothing);
    });

    testWidgets('on coming back, where the push status never said blocked', (
      tester,
    ) async {
      final (_, notifications, _) = await _pump(
        tester,
        status: PushStatus.registrationFailed,
        osEnabled: false,
      );
      await sendTest(tester);

      await comeBack(tester);
      expect(sentence, findsOneWidget, reason: 'still blocked');

      notifications.enabled = true;
      await comeBack(tester);
      expect(sentence, findsNothing);
    });
  });
}
