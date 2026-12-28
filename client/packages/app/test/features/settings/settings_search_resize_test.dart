// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What somebody typed into "Search settings" stays there when the window
/// crosses the width that swaps the two-pane layout for the drill-in.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_design_system/design_system.dart';

const _field = Key('settings-search');

Future<void> _pumpSettings(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: SettingsPanesScaffold(
        title: 'Settings',
        backTooltip: 'Back',
        backFallback: '/',
        searchEntries: const [
          SettingsEntry('looks', 'Theme'),
          SettingsEntry('sound', 'Volume'),
        ],
        groups: [
          SettingsPaneGroup(
            label: 'You',
            panes: [
              for (final (id, label) in [
                ('looks', 'Looks'),
                ('sound', 'Sound'),
              ])
                SettingsPane(
                  id: id,
                  label: label,
                  builder: (context) => Text('pane $id'),
                ),
            ],
          ),
        ],
      ),
    ),
  );
  await tester.pump();
}

Future<void> _resize(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 800);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

String _typed(WidgetTester tester) => tester
    .state<EditableTextState>(
      find.descendant(
        of: find.byKey(_field),
        matching: find.byWidgetPredicate((w) => w is EditableText),
      ),
    )
    .textEditingValue
    .text;

void main() {
  testWidgets('the typed search survives narrowing and widening', (
    tester,
  ) async {
    await _pumpSettings(tester);
    await tester.enterText(find.byKey(_field), 'volu');
    await tester.pump();

    await _resize(tester, 700);
    expect(_typed(tester), 'volu');
    expect(find.text('Volume'), findsOneWidget);

    await _resize(tester, 1000);
    expect(_typed(tester), 'volu');
  });

  testWidgets('it is still there after a phone leaves an open pane', (
    tester,
  ) async {
    await _pumpSettings(tester);
    await tester.tap(find.text('Sound'));
    await tester.pump();
    await tester.enterText(find.byKey(_field), 'the');
    await tester.pump();

    await _resize(tester, 700);
    await tester.tap(find.byTooltip('Back to settings'));
    await _resize(tester, 700);

    expect(_typed(tester), 'the');
  });
}
