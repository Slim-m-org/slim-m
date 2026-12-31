// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Driving a settings row that opens its choices, as a person does.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';

import 'async_wait.dart';

/// The select row named [label], open or not.
SettingsSelectRow<Object?> selectRow(WidgetTester tester, String label) =>
    tester.widget(_row(label));

/// What the row named [label] says is chosen.
String shownChoice(WidgetTester tester, String label) {
  final row = selectRow(tester, label);
  return row.choices.singleWhere((c) => c.value == row.value).label;
}

/// Opens the row named [label] and picks [choice].
Future<void> choose(WidgetTester tester, String label, String choice) async {
  await openChoices(tester, label);
  await tester.tap(find.text(choice).last);
  await pumpFrames(tester, frames: 30);
}

/// Opens the row named [label].
Future<void> openChoices(WidgetTester tester, String label) async {
  await tester.ensureVisible(_row(label));
  await tester.pump();
  await tester.tap(_row(label));
  await pumpFrames(tester, frames: 30);
}

Finder _row(String label) =>
    find.byWidgetPredicate((w) => w is SettingsSelectRow && w.label == label);
