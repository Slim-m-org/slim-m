// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A toolbar button that regains focus when its popup closes must not keep the toolbar open once the pointer leaves.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/action_labels.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';

import 'message_hover_toolbar_support.dart';
import 'message_row_harness.dart';

void main() {
  setUp(() => TestWidgetsFlutterBinding.ensureInitialized());

  testWidgets('the toolbar goes once the picker closes and the pointer leaves', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(hoverRow(message()), platform: TargetPlatform.linux),
    );
    final mouse = await hoverMouse(tester);
    await hoverHover(tester, mouse, find.byType(MessageRow));
    final react = find.bySemanticsLabel(ActionLabels.addReaction);
    // The button holds focus when the picker opens, as it does after a key walk to it.
    Focus.of(tester.element(react)).requestFocus();
    await tester.pump();

    await tester.tap(react);
    await tester.pumpAndSettle();
    tester.testTextInput.enterText('heart');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    await mouse.moveTo(const Offset(-50, -50));
    await tester.pumpAndSettle();
    expect(hoverPlate, findsNothing);
  });
}
