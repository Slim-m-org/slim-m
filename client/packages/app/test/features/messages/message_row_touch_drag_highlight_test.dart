// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A finger dragging a code block sideways must not leave the row lit.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_design_system/design_system.dart';

import 'message_row_harness.dart';

Widget _row() => harness(
  Align(
    alignment: Alignment.topCenter,
    child: SizedBox(
      height: 200,
      child: MessageRow(
        message: message(content: '```\n${'x' * 300}\n```'),
        grouped: false,
        showNewDivider: false,
        knownUsernames: const {},
        actions: noActions,
        editing: false,
        callbacks: MessageRowCallbacks(
          onRetry: () {},
          onDiscard: () {},
          onPickReaction: (_) {},
          onReactionTap: (_) {},
          onVote: (_) {},
          onSubmitEdit: (_) {},
          onCancelEdit: () {},
        ),
      ),
    ),
  ),
);

Color? _fill(WidgetTester tester) =>
    (tester
                .widget<AnimatedContainer>(find.byKey(MessageRow.hoverFillKey))
                .decoration
            as BoxDecoration?)
        ?.color;

void main() {
  testWidgets('a touch drag across a code block leaves the row unlit', (
    tester,
  ) async {
    await tester.pumpWidget(_row());
    await tester.pump(const Duration(milliseconds: 500));

    final code = find
        .byWidgetPredicate((w) => w is SingleChildScrollView)
        .first;
    final touch = await tester.startGesture(
      tester.getCenter(code),
      kind: PointerDeviceKind.touch,
    );
    await touch.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 100));
    await touch.moveBy(const Offset(-40, 0));
    expect(_fill(tester), Colors.transparent, reason: 'mid-drag');
    await touch.up();
    await tester.pump(const Duration(milliseconds: 500));

    expect(_fill(tester), Colors.transparent);
  });

  testWidgets('a mouse drag across a code block unlights once it leaves', (
    tester,
  ) async {
    await tester.pumpWidget(_row());
    await tester.pump(const Duration(milliseconds: 500));

    final code = find
        .byWidgetPredicate((w) => w is SingleChildScrollView)
        .first;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(code));
    await mouse.down(tester.getCenter(code));
    await mouse.moveBy(const Offset(-40, 0));
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(_fill(tester), AppTokens.light.rowHoverFill);

    await mouse.moveTo(const Offset(400, 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(_fill(tester), Colors.transparent);
  });
}
