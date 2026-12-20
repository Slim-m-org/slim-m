// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A running web app outlives its route (decision 0149): one page, one State,
/// whatever size the game is, and a small window that cannot leave the app.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart' show ResizeEdge;
import 'package:slimm_app/src/features/modules/providers/game_window_geometry.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/modules/widgets/running_game_page.dart';
import 'package:slimm_app/src/providers/chrome_cover.dart';
import 'package:slimm_app/src/widgets/covers_page.dart';

import 'web_app_harness.dart';

const _page = Key('game-window-page');
const _title = Key('game-window-title');

Rect _pageRect(WidgetTester tester) => tester.getRect(find.byKey(_page));

Future<void> _small(WidgetTester tester, WebAppRig rig) async {
  await rig.pump(tester);
  await rig.openPage(tester);
  await tester.tap(find.text('Back to chat'));
  await settle(tester);
}

Future<void> _drag(WidgetTester tester, Finder from, Offset by) async {
  final gesture = await tester.startGesture(tester.getCenter(from));
  await gesture.moveBy(by);
  await gesture.up();
  await settle(tester);
}

Future<void> _grip(WidgetTester tester, String edge, Offset by) async {
  final rect = tester.getRect(find.byKey(Key('game-window-grip-$edge')));
  final gesture = await tester.startGesture(rect.center);
  await gesture.moveBy(by);
  await gesture.up();
  await settle(tester);
}

void main() {
  group('one page through every size', () {
    webAppTest('the page State is the same object, full to small to full', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      final key = runningGamePageKey('c1', 'arena');
      final first = tester.state(find.byKey(key));
      final full = _pageRect(tester);
      await tester.tap(find.text('Back to chat'));
      await settle(tester);
      expect(tester.state(find.byKey(key)), same(first));
      expect(_pageRect(tester).width, lessThan(full.width));
      unawaited(rig.router.push('/play/c1/arena'));
      await settle(tester);
      expect(tester.state(find.byKey(key)), same(first));
      expect(_pageRect(tester), full);
      expect(rig.server.sessions, 1);
      expect(rig.host.calls.where((c) => c.startsWith('open ')), hasLength(1));
      expect(rig.host.calls, isNot(contains('close')));
    });

    webAppTest('Make it big brings the same page back full size', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      await tester.tap(find.bySemanticsLabel('Make it big'));
      await settle(tester);
      expect(rig.container.read(runningGameProvider)?.size, GameSize.full);
      expect(find.text('Back to chat'), findsOneWidget);
    });

    webAppTest('Leave game in the small window closes the game', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      await tester.tap(find.bySemanticsLabel('Leave game'));
      await settle(tester);
      expect(rig.container.read(runningGameProvider), isNull);
      expect(rig.host.calls.last, 'close');
    });

    webAppTest('a small window is shown to the page, never told it is hidden', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      expect(rig.host.calls, isNot(contains('visible false')));
      expect(rig.host.calls, contains('visible true'));
    });
  });

  group('starting another game', () {
    webAppTest('asks first, and Keep playing leaves the running one alone', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      await rig.openPage(tester, 'chess');
      expect(find.text('Leave Low Poly Arena?'), findsOneWidget);
      await tester.tap(find.text('Keep playing'));
      await settle(tester);
      expect(rig.container.read(runningGameProvider)?.moduleId, 'arena');
      expect(rig.container.read(runningGameProvider)?.size, GameSize.small);
      expect(rig.host.calls, isNot(contains('close')));
    });

    webAppTest('Leave game closes the running one and starts the new one', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      await rig.openPage(tester, 'chess');
      await tester.tap(find.text('Leave game').last);
      await settle(tester);
      final running = rig.container.read(runningGameProvider);
      expect(running?.moduleId, 'chess');
      expect(running?.size, GameSize.full);
      expect(rig.server.sessions, 2);
    });
  });

  group('the small window', () {
    webAppTest('dragging by the title bar moves it and remembers where', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      final key = runningGamePageKey('c1', 'arena');
      final state = tester.state(find.byKey(key));
      final before = _pageRect(tester);
      await _drag(tester, find.byKey(_title), const Offset(-120, -80));
      expect(_pageRect(tester), before.shift(const Offset(-120, -80)));
      expect(tester.state(find.byKey(key)), same(state));
      expect(rig.host.rects.last, _pageRect(tester));
      expect(rig.container.read(gameWindowRectProvider), isNotNull);
    });

    webAppTest('a drag cannot take it past any edge of the window', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      await _drag(tester, find.byKey(_title), const Offset(4000, 4000));
      expect(_pageRect(tester).right, lessThanOrEqualTo(900));
      expect(_pageRect(tester).bottom, lessThanOrEqualTo(700));
      await _drag(tester, find.byKey(_title), const Offset(-4000, -4000));
      expect(_pageRect(tester).left, greaterThanOrEqualTo(0));
      expect(_pageRect(tester).top, greaterThanOrEqualTo(0));
    });

    webAppTest('every side and corner resizes it, inside the window', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      final start = _pageRect(tester);
      await _grip(tester, 'topLeft', const Offset(-60, -40));
      expect(_pageRect(tester).width, closeTo(start.width + 60, 0.5));
      expect(_pageRect(tester).height, closeTo(start.height + 40, 0.5));
      await _grip(tester, 'left', const Offset(-5000, 0));
      expect(_pageRect(tester).left, closeTo(gameWindowBorder, 0.5));
      await _grip(tester, 'top', const Offset(0, -5000));
      expect(_pageRect(tester).top, closeTo(gameWindowTitleHeight, 0.5));
      await _grip(tester, 'bottomRight', const Offset(5000, 5000));
      expect(_pageRect(tester).right, closeTo(900 - gameWindowBorder, 0.5));
      expect(_pageRect(tester).bottom, closeTo(700 - gameWindowBorder, 0.5));
      await _grip(tester, 'right', const Offset(-5000, 0));
      await _grip(tester, 'bottom', const Offset(0, -5000));
      final least = _pageRect(tester);
      expect(least.width + 2 * gameWindowBorder, gameWindowMinSize.width);
      expect(
        least.height + gameWindowTitleHeight + gameWindowBorder,
        gameWindowMinSize.height,
      );
      await _grip(tester, 'topRight', const Offset(30, 0));
      await _grip(tester, 'bottomLeft', const Offset(0, 30));
    });

    webAppTest('it stays inside the window when the window shrinks', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      tester.view.physicalSize = const Size(640, 420);
      await settle(tester);
      final rect = _pageRect(tester);
      expect(rect.right, lessThanOrEqualTo(640));
      expect(rect.bottom, lessThanOrEqualTo(420));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.top, greaterThanOrEqualTo(0));
    });

    webAppTest('it opens bottom right, clear of the composer', (tester) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      final rect = _pageRect(tester);
      expect(rect.right, 900 - gameWindowMargin - gameWindowBorder);
      expect(rect.bottom, 700 - gameWindowMargin - gameWindowBorder);
    });
  });

  group('a compact width', () {
    webAppTest('shows a slim bar, with the page kept and not shown', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      final key = runningGamePageKey('c1', 'arena');
      final state = tester.state(find.byKey(key));
      tester.view.physicalSize = const Size(400, 800);
      await settle(tester);
      await tester.tap(find.text('Back'));
      await settle(tester);
      expect(find.text('Low Poly Arena is running'), findsOneWidget);
      expect(tester.state(find.byKey(key)), same(state));
      expect(rig.host.calls.last, 'visible false');
      expect(rig.host.calls, isNot(contains('close')));
      await tester.tap(find.text('Low Poly Arena is running'));
      await settle(tester);
      expect(rig.container.read(runningGameProvider)?.size, GameSize.full);
      expect(rig.host.calls.last, 'focus');
    });

    webAppTest('a screen reader can return to the game from the bar', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final rig = WebAppRig();
      await rig.pump(tester);
      tester.view.physicalSize = const Size(400, 800);
      await rig.openPage(tester);
      await tester.tap(find.text('Back'));
      await settle(tester);
      tester.semantics.tap(
        find.semantics.byLabel('Low Poly Arena is running. Return to it'),
      );
      await settle(tester);
      expect(rig.container.read(runningGameProvider)?.size, GameSize.full);
      semantics.dispose();
    });

    webAppTest('the bar can leave the game', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      tester.view.physicalSize = const Size(400, 800);
      await rig.openPage(tester);
      await tester.tap(find.text('Back'));
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('Leave game'));
      await settle(tester);
      expect(rig.container.read(runningGameProvider), isNull);
      expect(rig.host.calls.last, 'close');
      expect(find.text('Low Poly Arena is running'), findsNothing);
    });
  });

  group('the native view in the small window', () {
    webAppTest('steps aside for a dialog and comes back', (tester) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      unawaited(
        showDialog<void>(
          context: rig.router.routerDelegate.navigatorKey.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Sure?')),
        ),
      );
      await settle(tester);
      expect(rig.host.calls.last, 'visible false');
      Navigator.of(tester.element(find.text('Sure?'))).pop();
      await settle(tester);
      expect(rig.host.calls, contains('visible true'));
      expect(rig.host.calls.last, anyOf('visible true', 'focus'));
    });

    webAppTest('steps aside for a menu that is not a route', (tester) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      final overlay =
          rig.router.routerDelegate.navigatorKey.currentState!.overlay!;
      final entry = OverlayEntry(
        builder: (_) => const CoversPage(child: SizedBox()),
      );
      overlay.insert(entry);
      await settle(tester);
      expect(rig.container.read(pageCoversProvider), 1);
      expect(rig.host.calls.last, 'visible false');
      entry
        ..remove()
        ..dispose();
      await settle(tester);
      expect(rig.host.calls.last, anyOf('visible true', 'focus'));
    });
  });

  group('geometry', () {
    const region = Size(900, 700);

    test('a resize never goes below the minimum or past the window', () {
      const start = Rect.fromLTWH(300, 300, 400, 300);
      final small = resized(
        start,
        ResizeEdge.bottomRight,
        const Offset(-900, -900),
        region,
      );
      expect(small.size, gameWindowMinSize);
      final big = resized(
        start,
        ResizeEdge.topLeft,
        const Offset(-900, -900),
        region,
      );
      expect(big.topLeft, Offset.zero);
    });

    test('a window larger than the app is brought down to it', () {
      final fit = keepInside(const Rect.fromLTWH(-50, -50, 2000, 2000), region);
      expect(fit, Offset.zero & region);
    });
  });
}
