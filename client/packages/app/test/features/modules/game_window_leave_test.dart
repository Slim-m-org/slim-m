// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a game ends and what it takes with it: a page that never started is
/// not kept, routes that closed do not come back, and the keyboard is the
/// small window's only when the player asked for it.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';

import 'web_app_harness.dart';

String _location(WebAppRig rig) => rig
    .router
    .routerDelegate
    .currentConfiguration
    .matches
    .map((m) => m.matchedLocation)
    .join(' > ');

Future<void> _systemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settle(tester);
}

void main() {
  group('system Back on a page that is not live', () {
    webAppTest('leaves a game handed to the browser', (tester) async {
      final rig = WebAppRig(useHost: false);
      await rig.pump(tester);
      tester.view.physicalSize = const Size(400, 800);
      await rig.openPage(tester);
      expect(find.text('This app opened in your browser.'), findsOneWidget);
      await _systemBack(tester);
      expect(rig.container.read(runningGameProvider), isNull);
      expect(find.text('Low Poly Arena is running'), findsNothing);
    });

    webAppTest('leaves a game that found the room full', (tester) async {
      final rig = WebAppRig(server: WebAppServer(playing: 12));
      await rig.pump(tester);
      await rig.openPage(tester);
      await _systemBack(tester);
      expect(rig.container.read(runningGameProvider), isNull);
    });

    webAppTest('keeps a game that is playing, as a small window', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      await _systemBack(tester);
      expect(rig.container.read(runningGameProvider)?.size, GameSize.small);
    });
  });

  group('a route that ended stays ended', () {
    webAppTest('a refresh does not open a game that ended under a sheet', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      unawaited(
        showModalBottomSheet<void>(
          context: rig.router.routerDelegate.navigatorKey.currentContext!,
          builder: (_) => const SizedBox(height: 100, child: Text('sheet')),
        ),
      );
      await settle(tester);
      rig.host.emit(WebAppEvent.left);
      await settle(tester);
      Navigator.of(tester.element(find.text('sheet'))).pop();
      await settle(tester);
      expect(_location(rig), '/');
      rig.router.refresh();
      await settle(tester);
      expect(rig.container.read(runningGameProvider), isNull);
      expect(rig.server.sessions, 1);
    });

    webAppTest('a second game over a full one leaves nothing of the first', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      await rig.openPage(tester, 'chess');
      await tester.tap(find.text('Leave game').last);
      await settle(tester);
      expect(rig.container.read(runningGameProvider)?.moduleId, 'chess');
      await tester.tap(find.text('Back to chat'));
      await settle(tester);
      expect(_location(rig), '/');
      expect(find.text('home'), findsOneWidget);
    });
  });

  group('the keyboard', () {
    webAppTest('Make it big gives it to the game', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      await tester.tap(find.text('Back to chat'));
      await settle(tester);
      rig.host.calls.clear();
      await tester.tap(find.bySemanticsLabel('Make it big'));
      await settle(tester);
      expect(rig.host.calls, contains('focus'));
    });

    webAppTest('a press in another window of the app is not for the game', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      await tester.tap(find.text('Back to chat'));
      await settle(tester);
      final elsewhere = PointerDownEvent(
        viewId: tester.view.viewId + 7,
        position: const Offset(20, 300),
      );
      GestureBinding.instance.pointerRouter.route(elsewhere);
      await settle(tester);
      expect(rig.host.calls, isNot(contains('release')));
      GestureBinding.instance.pointerRouter.route(
        PointerDownEvent(
          viewId: tester.view.viewId,
          position: const Offset(20, 300),
        ),
      );
      await settle(tester);
      expect(rig.host.calls, contains('release'));
    });
  });

  group('the slim bar and the small window title', () {
    webAppTest('the bar can be reached and used with the keyboard', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester, home: const TextField());
      tester.view.physicalSize = const Size(400, 800);
      await rig.openPage(tester);
      await tester.tap(find.text('Back'));
      await settle(tester);
      var reached = false;
      for (var i = 0; i < 8 && !reached; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final focused = FocusManager.instance.primaryFocus?.context;
        reached =
            focused != null &&
            find
                .ancestor(
                  of: find.byElementPredicate((e) => e == focused),
                  matching: find.byKey(const Key('game-slim-bar-open')),
                )
                .evaluate()
                .isNotEmpty;
      }
      expect(reached, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(rig.container.read(runningGameProvider)?.size, GameSize.full);
    });

    webAppTest('a game that crashed is not said to be running', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      tester.view.physicalSize = const Size(400, 800);
      await rig.openPage(tester);
      await tester.tap(find.text('Back'));
      await settle(tester);
      rig.host.emit(WebAppEvent.crashed);
      await settle(tester);
      expect(find.text('Low Poly Arena is running'), findsNothing);
      expect(find.text('Low Poly Arena stopped'), findsOneWidget);
    });

    webAppTest('the title fits its bar at 200% text', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      await tester.tap(find.text('Back to chat'));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await settle(tester);
      final bar = tester.getRect(find.byKey(const Key('game-window-title')));
      expect(
        tester.getRect(find.text('Low Poly Arena')).height,
        lessThanOrEqualTo(bar.height),
      );
    });
  });
}
