// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The message menu and the bar under the pointer are in the tree a desktop
/// screen reader walks. Both hang from one row, and Flutter kept only one anchor
/// per semantics node, so on Linux neither was there.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/traversal_tree.dart';
import 'message_hover_toolbar_support.dart';
import 'message_row_harness.dart';

void main() {
  testWidgets('the bar under the pointer and the menu can both be walked to', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      harness(
        ListView(
          padding: const EdgeInsets.only(top: 100),
          children: [hoverRow(message())],
        ),
      ),
    );
    final row = tester.getCenter(find.byKey(ValueKey(message().id)));

    final mouse = await hoverMouse(tester);
    await mouse.moveTo(row);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(traversalTree(tester), contains('Message actions'));

    await tester.tapAt(row, buttons: kSecondaryButton);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(traversalTree(tester), contains('Copy text'));
    handle.dispose();
  });
}
