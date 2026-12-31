// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A server alert that comes or goes by itself moves nothing a pointer could be on.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_alerts/providers/admin_alerts.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';

import '../../ui_snapshot_support.dart';

const _alerts = api.AdminAlerts(
  muted: false,
  alerts: [
    api.AdminAlert(
      kind: 'backup',
      subject: '',
      detail: 'The nightly backup failed: drill: integrity_check failed.',
      raisedAt: 1700000000000,
    ),
  ],
);

final _open = StateProvider<api.AdminAlerts?>((ref) => null);

const _banner = Key('admin-alert-banner');

Future<void> _set(WidgetTester tester, api.AdminAlerts? alerts) async {
  ProviderScope.containerOf(
    tester.element(find.byKey(ChannelRail.surfaceKey)),
    listen: false,
  ).read(_open.notifier).state = alerts;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

/// Where the things a pointer aims at stand: rail rows, and the page's own header.
Map<String, Rect> _places(WidgetTester tester) {
  Finder inRail(String text) => find.descendant(
    of: find.byKey(ChannelRail.surfaceKey),
    matching: find.text(text),
  );
  return {
    for (final name in ['general', 'design', 'Search'])
      name: tester.getRect(inRail(name).first),
    for (final text in find.text('general').evaluate().indexed)
      'general ${text.$1}': tester.getRect(find.text('general').at(text.$1)),
  };
}

void main() {
  setUpAll(loadRealFonts);

  const cases = {
    'laptop-1280': '/channels/c-general',
    'phone-portrait': '/channels',
  };
  for (final entry in cases.entries) {
    testWidgets('an alert comes and goes without moving ${entry.key}', (
      tester,
    ) async {
      await renderSurface(
        tester,
        entry.value,
        entry.key,
        darkAndLight,
        'admin-alert-shell-${entry.key}-$darkAndLight',
        overrides: [
          adminAlertsProvider.overrideWith((ref) async => ref.watch(_open)),
        ],
        afterSettle: (tester) async {
          final before = _places(tester);

          await _set(tester, _alerts);
          expect(find.byKey(_banner), findsOneWidget);
          expect(_places(tester), before);

          await _set(tester, null);
          expect(find.byKey(_banner), findsNothing);
          expect(_places(tester), before);

          await _set(tester, _alerts);
        },
      );
    });
  }
}
