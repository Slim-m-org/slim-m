// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finds, reaches and presses the tiles of the theme bar.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'themes_rig.dart';

final themeBar = byKey('theme-bar-list');

ScrollPosition barPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: themeBar,
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axis == Axis.horizontal,
        ),
      ),
    )
    .position;

/// Scrolls the bar from its start until the tile with [key] is in full view.
Future<void> reachTile(WidgetTester tester, Key key) async {
  final at = barPosition(tester)..jumpTo(0);
  await tester.pump();
  while (find.byKey(key).evaluate().isEmpty && at.extentAfter > 0) {
    at.jumpTo((at.pixels + 100).clamp(0, at.maxScrollExtent));
    await tester.pump();
  }
  await tester.ensureVisible(find.byKey(key));
  await settle(tester);
}

Future<void> chooseTile(WidgetTester tester, Key key) async {
  await reachTile(tester, key);
  await tester.tap(find.byKey(key));
  await settle(tester);
}

Semantics tileSemantics(WidgetTester tester, Key key) => tester.widget(
  find
      .descendant(
        of: find.byKey(key),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label != null,
        ),
      )
      .first,
);

bool tileMarked(WidgetTester tester, Key key) =>
    tileSemantics(tester, key).properties.selected!;

/// Whether the whole tile lies inside the bar.
void expectTileInView(WidgetTester tester, Key key) {
  final tile = tester.getRect(find.byKey(key));
  final bar = tester.getRect(themeBar);
  expect(tile.left, greaterThanOrEqualTo(bar.left));
  expect(tile.right, lessThanOrEqualTo(bar.right));
}
