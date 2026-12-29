// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An open submenu whose entry goes away closes; it does not turn into the next entry's.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/control_menu_entries.dart';
import 'package:slimm_app/src/widgets/control_options_menu.dart';
import 'package:slimm_design_system/design_system.dart';

ControlSubmenu _submenu(String label, String option) => ControlSubmenu(
  label: label,
  icon: AppIcons.settings,
  options: [ControlOption(label: option, onSelected: () {})],
);

void main() {
  testWidgets('switching the soundboard off closes its clips', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final soundboard = ValueNotifier(true);
    addTearDown(soundboard.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Center(
            child: ValueListenableBuilder(
              valueListenable: soundboard,
              builder: (_, isOn, _) => ControlOptionsMenu(
                optionsLabel: 'More options',
                options: [
                  if (isOn) _submenu('Soundboard', 'airhorn'),
                  _submenu('Canvas', 'Show in dock'),
                ],
                child: const SizedBox(width: 40, height: 40),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('More options'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Soundboard'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('airhorn'), findsOneWidget);
    expect(find.text('Show in dock'), findsNothing);

    soundboard.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('airhorn'), findsNothing);
    expect(find.text('Show in dock'), findsNothing);
  });
}
