// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Drives a colour row and the picker it opens.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

import 'async_wait.dart';

/// The row labelled [label], whatever colour it shows.
Finder colourRow(String label) =>
    find.bySemanticsLabel(RegExp('^${RegExp.escape(label)}, '));

final hexField = find.byKey(AppColourPicker.hexFieldKey);
final doneButton = find.byKey(AppColourPicker.confirmKey);

Future<void> tapAndPump(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await pumpFrames(tester, frames: 20);
}

Future<void> openColourRow(WidgetTester tester, String label) =>
    tapAndPump(tester, colourRow(label));

/// Opens [label]'s picker, types [hex] and keeps it.
Future<void> pickHex(WidgetTester tester, String label, String hex) async {
  await openColourRow(tester, label);
  await tester.enterText(hexField, hex);
  await tester.pump();
  await tapAndPump(tester, doneButton);
}
