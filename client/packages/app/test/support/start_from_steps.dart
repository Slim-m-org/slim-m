// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reading and using the "Start from" field of the create step.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/widgets/join_profile_choice.dart';

import 'async_wait.dart';

final startFromField = find.byKey(startFromFieldKey);

/// What the closed field says is chosen.
String startingFrom(WidgetTester tester) =>
    tester.widget<Semantics>(startFromField).properties.value!;

Future<void> openStartFrom(WidgetTester tester) async {
  await tester.ensureVisible(startFromField);
  await tester.tap(startFromField);
  await pumpFrames(tester, frames: 20);
}

/// Opens the field and takes the row labelled [row].
Future<void> startFrom(WidgetTester tester, String row) async {
  await openStartFrom(tester);
  // The open list is on top, so its row is the last of that name.
  await tester.tap(find.text(row).last);
  await pumpFrames(tester, frames: 20);
}
