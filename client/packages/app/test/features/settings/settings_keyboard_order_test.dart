// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tab walks the list of a wide settings window through before it enters the open page.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('the list and the open page are each walked in one piece', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: SettingsPanesScaffold(
          title: 'Settings',
          backTooltip: 'Back',
          backFallback: '/',
          groups: [
            SettingsPaneGroup(
              label: 'You',
              panes: [
                for (var i = 0; i < 6; i++)
                  SettingsPane(
                    id: 'p$i',
                    label: 'Pane $i',
                    builder: (context) => Column(
                      children: [
                        for (var row = 0; row < 6; row++)
                          TextButton(onPressed: () {}, child: Text('Row $row')),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    final sides = <bool>[];
    for (var i = 0; i < 16; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      sides.add(FocusManager.instance.primaryFocus!.rect.center.dx < 240);
    }

    var crossings = 0;
    for (var i = 1; i < sides.length; i++) {
      if (sides[i] != sides[i - 1]) crossings++;
    }
    expect(crossings, lessThanOrEqualTo(2), reason: '$sides');
  });
}
