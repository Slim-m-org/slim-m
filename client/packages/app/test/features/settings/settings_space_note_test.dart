// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A pane whose settings are kept per Space names the Space under its title,
/// once, whether it stands beside the nav or fills a phone.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/widgets/settings_pane.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_pane_body.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_sub_pages.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

final _info = api.Version.fromJson(const {
  'name': 'slim-m',
  'version': '0.170.0',
  'protocol': 1,
  'capabilities': <String>[],
  'space_name': 'Book club',
});

Future<void> _pump(
  WidgetTester tester, {
  required bool perSpace,
  required bool heading,
}) async {
  final contentKey = GlobalKey();
  final stack = SettingsSubPageStack();
  addTearDown(stack.dispose);
  final pane = SettingsPane(
    id: 'p',
    label: 'Notifications',
    icon: AppIcons.notificationsOn,
    perSpace: perSpace,
    builder: (_) => const Text('content'),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [serverInfoProvider.overrideWith((ref) async => _info)],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SettingsPaneBody(
            page: pane,
            pane: pane,
            onTab: (_) {},
            contentKey: contentKey,
            stack: stack,
            pageKey: (_) => GlobalKey(),
            showHeading: heading,
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
}

void main() {
  for (final heading in [true, false]) {
    testWidgets('names the Space above the settings (heading: $heading)', (
      tester,
    ) async {
      await _pump(tester, perSpace: true, heading: heading);

      final note = find.text('Only for Book club');
      expect(note, findsOneWidget);
      expect(
        tester.getBottomLeft(note).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('content')).dy),
      );
    });
  }

  testWidgets('a pane about this device or the app names no Space', (
    tester,
  ) async {
    await _pump(tester, perSpace: false, heading: true);
    expect(find.textContaining('Book club'), findsNothing);
  });
}
