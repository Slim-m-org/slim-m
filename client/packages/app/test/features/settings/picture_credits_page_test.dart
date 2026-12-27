// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > About slim-m lists the credit of every picture the app ships.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/official_themes.dart';
import 'package:slimm_app/src/features/settings/widgets/app_info_section.dart';
import 'package:slimm_app/src/features/settings/widgets/picture_credits_page.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_harness.dart' show mockAppVersion;
import 'themes_rig.dart' show settle, tapIn;

void main() {
  setUpAll(mockAppVersion);

  testWidgets('About opens the credits, one for every shipped picture', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(officialThemesProvider.future));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: 1.3,
            maxScaleFactor: 1.3,
            child: child!,
          ),
          home: SettingsPanesScaffold(
            title: 'Settings',
            backTooltip: 'Back to channels',
            backFallback: '/',
            initialPaneId: 'about',
            groups: [
              SettingsPaneGroup(
                label: 'Help',
                panes: [
                  SettingsPane(
                    id: 'about',
                    label: 'About slim-m',
                    builder: (_) => const AppInfoSection(),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    await settle(tester);
    await tapIn(tester, find.byKey(AppInfoSection.pictureCreditsKey));

    final index =
        jsonDecode(File('assets/themes/index.json').readAsStringSync())
            as Map<String, dynamic>;
    final shipped = [
      for (final theme in index['themes'] as List)
        if ((theme as Map<String, dynamic>)['picture'] != null) theme,
    ];
    expect(shipped, hasLength(8));
    for (final theme in shipped) {
      final row = find.byKey(PictureCreditsPage.rowKey(theme['id'] as String));
      final credit = theme['credit'] as Map<String, dynamic>;
      for (final part in ['title', 'author', 'licence']) {
        expect(
          find.descendant(
            of: row,
            matching: find.textContaining(credit[part] as String),
          ),
          findsOneWidget,
          reason: '${theme['id']} $part',
        );
      }
      expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
      expect(tester.getRect(row).right, lessThanOrEqualTo(360));
    }
  });
}
