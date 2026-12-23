// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Nothing a menu or the dock's handle did keeps the controls over the film
/// once the pointer or the finger is done with them.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_hint.dart';
import 'package:slimm_design_system/design_system.dart' show AppIcons;

import '../../support/fullscreen_menu_rig.dart';

Future<void> _tapAt(WidgetTester tester, Offset at) async {
  final finger = await tester.startGesture(at, kind: PointerDeviceKind.touch);
  await tester.pump(const Duration(milliseconds: 40));
  await finger.up();
  await settleMenu(tester);
}

bool _focusIn(Finder of) {
  final focused = FocusManager.instance.primaryFocus?.context as Element?;
  if (focused == null) return false;
  var inside = false;
  final target = of.evaluate().single;
  focused.visitAncestorElements((e) => !(inside = e == target));
  return inside;
}

Future<void> _tabTo(WidgetTester tester, Finder of) async {
  for (var i = 0; i < 30 && !_focusIn(of); i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(_focusIn(of), isTrue, reason: 'the keyboard reaches it');
}

void _expectAllGone() {
  expect(menuViewHeader, findsNothing, reason: 'the view idles out');
  expect(captionsChip.hitTestable(), findsNothing, reason: 'the dock with it');
}

const _video = Offset(400, 200);

void main() {
  for (final sound in [true, false]) {
    testWidgets(
      'a phone shows a folded dock and it idles again, sound=$sound',
      (tester) async {
        // Unpinned: the phone dock has no room for a sixth button.
        await openMenuView(
          tester,
          window: const Size(390, 844),
          sound: sound,
          pinned: false,
        );
        const picture = Offset(200, 200);
        await _tapAt(tester, tester.getCenter(find.byTooltip('Hide controls')));
        await lingerMenu(tester);
        await _tapAt(tester, picture);
        await _tapAt(tester, tester.getCenter(find.byTooltip('Show controls')));
        expect(captionsChip.hitTestable(), findsOneWidget);
        await lingerMenu(tester);
        _expectAllGone();
      },
    );

    for (final (name, wait) in [
      ('quick', const Duration(milliseconds: 100)),
      ('slow', const Duration(seconds: 2)),
    ]) {
      testWidgets(
        'a $name click on Show unfolds and does not pin, sound=$sound',
        (tester) async {
          await openMenuView(tester, sound: sound);
          final mouse = await MenuMouse.over(tester);
          await mouse.click(find.byTooltip('Hide controls'));
          await mouse.walk(_video);
          await lingerMenu(tester);
          // Onto the bottom edge, which peeks the folded dock up.
          await mouse.walk(const Offset(960, 1070));
          await tester.pump(wait);
          await mouse.click(find.byTooltip('Show controls'));
          expect(find.byTooltip('Hide controls'), findsOneWidget);
          await mouse.walk(_video);
          await settleMenu(tester);
          expect(captionsChip.hitTestable(), findsOneWidget);
          await lingerMenu(tester);
          _expectAllGone();
        },
      );
    }

    testWidgets('Escape out of More and its submenu lets go, sound=$sound', (
      tester,
    ) async {
      await openMenuView(tester, sound: sound, pinned: false);
      final mouse = await MenuMouse.over(tester);
      await mouse.click(find.byTooltip('More'));
      await mouse.click(find.text('Soundboard'));
      for (var i = 0; i < 2 && anyMenu.evaluate().isNotEmpty; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settleMenu(tester);
      }
      expect(anyMenu, findsNothing);
      await lingerMenu(tester);
      _expectAllGone();
    });

    testWidgets('Escape out of the microphone submenu lets go, sound=$sound', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await openMenuView(tester, sound: sound);
      final mouse = await MenuMouse.over(tester);
      await mouse.click(find.bySemanticsLabel('Microphone options'));
      await mouse.click(find.text('Microphone'));
      for (var i = 0; i < 2 && anyMenu.evaluate().isNotEmpty; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settleMenu(tester);
      }
      expect(anyMenu, findsNothing);
      await lingerMenu(tester);
      _expectAllGone();
      semantics.dispose();
    });
  }

  testWidgets('a menu opened by keyboard and closed by Escape keeps them', (
    tester,
  ) async {
    await openMenuView(tester);
    await _tabTo(tester, captionsChip);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleMenu(tester);
    expect(anyMenu, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await lingerMenu(tester);
    expect(anyMenu, findsNothing);
    expect(menuViewHeader, findsOneWidget);
  });

  testWidgets('a window shrunk under an open menu lets go', (tester) async {
    await openMenuView(tester);
    await reachIntoMenu(tester, captionsChip);
    tester.view.physicalSize = const Size(500, 800);
    await settleMenu(tester);
    await lingerMenu(tester);
    expect(anyMenu, findsNothing);
    _expectAllGone();
  });

  testWidgets('a long press holds the view while its sheet is open', (
    tester,
  ) async {
    await openMenuView(tester, window: const Size(390, 844), pinned: false);
    await tester.longPress(find.byIcon(AppIcons.mic));
    await settleMenu(tester);
    expect(anyMenu, findsNothing, reason: 'a sheet on a phone');
    expect(find.text('Microphone'), findsOneWidget);
    await lingerMenu(tester);
    expect(menuViewHeader, findsOneWidget, reason: 'held by the sheet');
    await _tapAt(tester, const Offset(200, 40));
    expect(find.text('Microphone'), findsNothing);
    await lingerMenu(tester);
    _expectAllGone();
  });

  testWidgets('a tablet tap outside a menu closes the menu alone', (
    tester,
  ) async {
    await openMenuView(tester, window: const Size(1180, 820));
    await _tapAt(tester, tester.getCenter(captionsChip));
    expect(anyMenu, findsOneWidget);
    await _tapAt(tester, const Offset(300, 200));
    expect(anyMenu, findsNothing);
    expect(menuViewHeader, findsOneWidget, reason: 'the controls stay');
    expect(captionsChip.hitTestable(), findsOneWidget);
    await _tapAt(tester, const Offset(300, 200));
    _expectAllGone();
  });

  testWidgets('a keyboard keeps its controls, also after a mouse nudge', (
    tester,
  ) async {
    await openMenuView(tester);
    await _tabTo(tester, captionsChip);
    await lingerMenu(tester);
    expect(menuViewHeader, findsOneWidget, reason: 'focus holds the view');
    final mouse = await MenuMouse.over(tester);
    await mouse.walk(_video);
    await lingerMenu(tester);
    expect(menuViewHeader, findsNothing, reason: 'the pointer took over');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await settleMenu(tester);
    await _tabTo(tester, captionsChip);
    await lingerMenu(tester);
    expect(menuViewHeader, findsOneWidget, reason: 'and the keyboard again');
  });

  for (final width in const [320.0, 360.0, 390.0]) {
    testWidgets('the dock fits a $width pane with Soundboard pinned', (
      tester,
    ) async {
      await openMenuView(tester, window: Size(width, 800));
      // An overflow fails the test by itself; this is that Leave is on screen.
      final leave = tester.getRect(find.byIcon(AppIcons.leaveCall));
      expect(leave.right, lessThanOrEqualTo(width));
      expect(find.byTooltip('More').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('a hint goes with the dock it points at', (tester) async {
    await openMenuView(tester, window: const Size(500, 800));
    await tester.pump(dockHintDuration ~/ 8);
    expect(find.byKey(DockHintAnchor.bubbleKey), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await settleMenu(tester);
    expect(menuViewHeader, findsNothing);
    expect(find.byKey(DockHintAnchor.bubbleKey), findsNothing);
  });
}
