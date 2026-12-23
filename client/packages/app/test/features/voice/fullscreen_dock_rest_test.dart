// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A mouse left beside the full screen dock does not keep it up, one resting
/// on the card or its handle does, and large text fits the narrowest phones.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/watch_seek_row.dart';
import 'package:slimm_app/src/widgets/dock_collapse.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fullscreen_menu_rig.dart';

/// Android 14 at 200 percent: small type doubles, large sizes barely grow.
class _SmallGrowsMost extends TextScaler {
  const _SmallGrowsMost();

  @override
  double scale(double fontSize) => fontSize < 30 ? fontSize * 2 : fontSize;

  @override
  double get textScaleFactor => 2;
}

const _besideDock = Offset(100, 780);

/// The canvas's case: a collapsible dock with no full screen view around it.
Future<void> _pumpDock(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: DockCollapse(
            collapsible: true,
            builder: (context, revealed) => SizedBox(
              width: 600,
              height: 60,
              child: Row(
                children: [
                  TextButton(onPressed: () {}, child: const Text('A')),
                  TextButton(onPressed: () {}, child: const Text('B')),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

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

  testWidgets('Tab just after a mouse move keeps the header and the dock', (
    tester,
  ) async {
    await openMenuView(tester, window: _window);
    final mouse = await MenuMouse.over(tester);
    await mouse.walk(_beside);
    for (var i = 0; i < 9; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await lingerMenu(tester);
    expect(menuViewHeader, findsOneWidget);
    expect(captionsChip.hitTestable(), findsOneWidget);
  });

  for (final (name, key) in [
    ('Tab', LogicalKeyboardKey.tab),
    ('a letter', LogicalKeyboardKey.keyA),
  ]) {
    testWidgets('$name in a peeked dock keeps it, a mouse beside it or not', (
      tester,
    ) async {
      await _pumpDock(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(100, 100));
      await mouse.moveTo(_besideDock);
      await settleMenu(tester);
      Focus.of(tester.element(find.text('A'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(key);
      await lingerMenu(tester);
      expect(find.text('A').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('a clicked tool does not hold the dock once the mouse goes', (
    tester,
  ) async {
    await _pumpDock(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(100, 100));
    await mouse.moveTo(_besideDock);
    await settleMenu(tester);
    await mouse.moveTo(tester.getCenter(find.text('A')));
    await mouse.down(tester.getCenter(find.text('A')));
    await mouse.up();
    Focus.of(tester.element(find.text('A'))).requestFocus();
    await tester.pump();
    await mouse.moveTo(const Offset(100, 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await lingerMenu(tester);
    expect(find.text('A').hitTestable(), findsNothing);
  });

  testWidgets('the seek row goes by how the times grow, not large sizes', (
    tester,
  ) async {
    await openMenuView(
      tester,
      window: const Size(375, 800),
      textScaler: const _SmallGrowsMost(),
    );
    final times = tester.getRect(find.byKey(WatchSeekRow.elapsedKey));
    final slider = tester.getRect(find.byKey(WatchSeekRow.sliderKey));
    expect(times.top, greaterThanOrEqualTo(slider.bottom));
  });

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
