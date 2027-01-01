// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The operator alert: who sees it, the live refetch, dismissal and the mute.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_alerts/providers/admin_alerts.dart';
import 'package:slimm_app/src/features/admin_alerts/widgets/admin_alert_rail_notice.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';
import 'package:slimm_design_system/design_system.dart';

import 'alerts_harness.dart';

const _banner = Key('admin-alert-banner');

Future<GoRouter> _pump(
  WidgetTester tester,
  FakeServer server, {
  int permissions = manageServerBit,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = server.container(permissions: permissions);
  addTearDown(container.dispose);
  addTearDown(server.events.close);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => const Scaffold(
          body: Align(
            alignment: Alignment.bottomLeft,
            child: SizedBox(width: 240, child: AdminAlertRailNotice()),
          ),
        ),
      ),
      GoRoute(
        path: Routes.spaceSettings,
        builder: (context, state) => const Text('storage pane'),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await _settle(tester);
  return router;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  testWidgets('a member never asks for the alerts and sees no banner', (
    tester,
  ) async {
    final server = FakeServer()..alerts = [alertJson()];

    await _pump(tester, server, permissions: 0);

    expect(find.byKey(_banner), findsNothing);
    expect(server.requests, isNot(contains('GET /space/alerts')));
  });

  testWidgets('an admin with an open alert sees it and View opens Storage', (
    tester,
  ) async {
    final server = FakeServer()..alerts = [alertJson()];
    final router = await _pump(tester, server);

    expect(find.byKey(_banner), findsOneWidget);
    expect(find.textContaining('Only 90 MB are free'), findsOneWidget);

    await tester.tap(find.byKey(const Key('admin-alert-view')));
    await _settle(tester);

    expect(router.state.uri.path, Routes.spaceSettings);
  });

  testWidgets('a recovered alert shows no banner', (tester) async {
    final server = FakeServer()
      ..alerts = [alertJson(resolvedAt: 1700000100000)];

    await _pump(tester, server);

    expect(find.byKey(_banner), findsNothing);
  });

  testWidgets('a muted admin sees no banner even with an open alert', (
    tester,
  ) async {
    final server = FakeServer()
      ..alerts = [alertJson()]
      ..muted = true;

    await _pump(tester, server);

    expect(find.byKey(_banner), findsNothing);
  });

  testWidgets('the live event refetches and the banner appears', (
    tester,
  ) async {
    final server = FakeServer();
    await _pump(tester, server);
    expect(find.byKey(_banner), findsNothing);

    server.alerts = [
      alertJson(kind: 'backup', detail: 'The nightly backup failed.'),
    ];
    server.events.add(const api.AdminAlertsChanged());
    await _settle(tester);

    expect(find.textContaining('The nightly backup failed.'), findsOneWidget);
  });

  testWidgets('dismissing hides it until the alert opens again', (
    tester,
  ) async {
    final server = FakeServer()..alerts = [alertJson()];
    await _pump(tester, server);

    await tester.tap(find.byKey(const Key('admin-alert-dismiss')));
    await _settle(tester);
    expect(find.byKey(_banner), findsNothing);

    server.events.add(const api.AdminAlertsChanged());
    await _settle(tester);
    expect(
      find.byKey(_banner),
      findsNothing,
      reason: 'the same opening stays hidden',
    );

    server.alerts = [alertJson(raisedAt: 1700009999999)];
    server.events.add(const api.AdminAlertsChanged());
    await _settle(tester);
    expect(find.byKey(_banner), findsOneWidget);
  });

  testWidgets('several open alerts read as the newest and a count', (
    tester,
  ) async {
    final server = FakeServer()
      ..alerts = [
        alertJson(kind: 'backup', detail: 'The nightly backup failed.'),
        alertJson(),
      ];

    await _pump(tester, server);

    expect(
      find.textContaining('The nightly backup failed. (+1 more)'),
      findsOneWidget,
    );
  });

  test('requests for old messages are answered where they are listed', () {
    api.AdminAlert of(String kind) =>
        api.AdminAlert(kind: kind, subject: '', detail: '', raisedAt: 1);
    expect(
      adminAlertPlace(of(claimRequestsAlert)),
      Routes.spaceSettingsPane(SpacePane.joining),
    );
    expect(
      adminAlertPlace(of('disk_low')),
      Routes.spaceSettingsPane(SpacePane.storage),
    );
    expect(
      adminAlertPlace(of('push_relay')),
      Routes.spaceSettingsPane(SpacePane.health),
    );
  });
}
