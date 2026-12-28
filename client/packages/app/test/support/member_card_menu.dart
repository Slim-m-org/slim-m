// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opens what a member card keeps behind one button.
library;

import 'package:flutter_test/flutter_test.dart';

/// Presses More on someone else's card, or nothing where it has none: a test
/// that expects a row to be absent has looked everywhere the card keeps rows.
Future<void> openCardMore(WidgetTester tester) =>
    _press(tester, find.bySemanticsLabel(RegExp('^More for ')));

/// Presses Edit profile on your own card.
Future<void> openEditProfile(WidgetTester tester) =>
    _press(tester, find.text('Edit profile'));

Future<void> _press(WidgetTester tester, Finder button) async {
  if (button.evaluate().isEmpty) return;
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}
