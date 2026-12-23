// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A mouse left beside the full screen dock does not keep it up, one resting
/// on the card or its handle does, and large text fits the narrowest phones.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fullscreen_menu_rig.dart';

const _window = Size(1600, 757);
const _beside = Offset(1300, 690);

void main() {
  testWidgets('resting beside the card lets the dock go', (tester) async {
    await openMenuView(tester, window: _window);
    final mouse = await MenuMouse.over(tester);
    await mouse.walk(_beside);
    await lingerMenu(tester);
    expect(menuViewHeader, findsNothing);
    expect(captionsChip.hitTestable(), findsNothing);
  });

  testWidgets('a peeked dock goes while the mouse rests beside it', (
    tester,
  ) async {
    await openMenuView(tester, window: _window, bot: false);
    final mouse = await MenuMouse.over(tester);
    await mouse.walk(const Offset(1300, 740));
    await settleMenu(tester);
    expect(find.byTooltip('More').hitTestable(), findsOneWidget);
    await lingerMenu(tester);
    expect(find.byTooltip('More').hitTestable(), findsNothing);
  });

  for (final (name, spot) in <(String, Finder Function())>[
    ('a control', () => captionsChip),
    ('the handle', () => find.byTooltip('Hide controls')),
  ]) {
    testWidgets('resting on $name keeps the dock', (tester) async {
      await openMenuView(tester, window: _window);
      final mouse = await MenuMouse.over(tester);
      await mouse.walk(tester.getCenter(spot()));
      await lingerMenu(tester);
      expect(captionsChip.hitTestable(), findsOneWidget);
    });
  }

  for (final width in const [280.0, 320.0, 375.0]) {
    testWidgets('large text fits a $width screen', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      // An overflow fails the test by itself.
      await openMenuView(tester, window: Size(width, 800));
      expect(find.byTooltip('More').hitTestable(), findsOneWidget);
    });
  }
}
