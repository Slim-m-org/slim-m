// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Making an invite the way somebody does: the button in the title bar, then
/// the sheet's own.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/action_labels.dart';
import 'package:slimm_design_system/design_system.dart';

import 'async_wait.dart';

/// The button in the title bar: a plus and the words, or the plus alone on a phone.
Finder inviteCreateButton() => find.byWidgetPredicate(
  (w) =>
      (w is AppButton &&
          w.label == ActionLabels.createInvite &&
          w.icon == AppIcons.add) ||
      (w is AppIconButton && w.semanticLabel == ActionLabels.createInvite),
);

/// What sends the sheet.
Finder inviteSheetSubmit() => find.byWidgetPredicate(
  (w) =>
      w is AppButton && w.label == ActionLabels.createInvite && w.icon == null,
);

Future<void> openInviteSheet(WidgetTester tester) async {
  await tester.tap(inviteCreateButton());
  await pumpFrames(tester, frames: 30);
  expect(find.text('Uses allowed'), findsOneWidget);
}

Future<void> submitInvite(WidgetTester tester) async {
  await tester.ensureVisible(inviteSheetSubmit());
  await tester.tap(inviteSheetSubmit());
  await pumpFrames(tester, frames: 30);
}
