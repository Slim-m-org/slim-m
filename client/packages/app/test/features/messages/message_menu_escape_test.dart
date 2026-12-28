// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A menu closed with Escape must not leave its row's hover toolbar on screen.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_hover_toolbar.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';

import 'message_row_harness.dart';

Widget _row(int n) => MessageRow(
  key: ValueKey('row $n'),
  message: message(),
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
);

final _plates = find.byKey(MessageHoverToolbar.plateKey);

Future<void> _rest(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  testWidgets('no toolbar stays behind after a right click and Escape', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        Column(
          children: [
            const TextField(autofocus: true),
            for (var n = 0; n < 3; n++) _row(n),
          ],
        ),
      ),
    );
    await _rest(tester);
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    for (var n = 0; n < 3; n++) {
      final at = tester.getCenter(find.byKey(ValueKey('row $n')));
      await mouse.moveTo(at);
      await tester.pump(const Duration(milliseconds: 300));
      await mouse.down(at);
      await tester.pump(kPressTimeout + const Duration(milliseconds: 20));
      await mouse.up();
      await _rest(tester);
      expect(find.text('Copy text'), findsOneWidget);
      expect(_plates, findsOneWidget, reason: 'the row the menu is for');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _rest(tester);
      expect(find.text('Copy text'), findsNothing);
      await mouse.moveTo(Offset.zero);
      await _rest(tester);
      expect(_plates, findsNothing, reason: 'row $n was left');
    }
  });
}
