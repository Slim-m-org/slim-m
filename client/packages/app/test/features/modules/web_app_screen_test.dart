// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The web app page (decision 0149): the native view over its rectangle, hidden
/// under anything above it, closed with the page, and the browser as fallback.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';
import 'package:slimm_design_system/design_system.dart';

import 'package:slimm_app/src/features/modules/widgets/running_game_page.dart';

import 'web_app_harness.dart';

void main() {
  webAppTest('opens the page url, sizes the view below the header, shows it', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    final open = rig.host.calls.firstWhere((c) => c.startsWith('open '));
    expect(
      open,
      'open http://localhost:8080/web-apps/arena/abc#t=tk1'
      '&s=ws%3A%2F%2Flocalhost%3A8080%2Fweb-apps%2Fsocket&theme=dark',
    );
    final rect = rig.host.rects.last;
    expect(rect.left, 0);
    expect(rect.width, 900);
    expect(rect.top, greaterThan(20));
    expect(rect.bottom, 700);
    expect(rig.host.calls.last, 'focus');
    expect(rig.host.calls, contains('visible true'));
    expect(find.text('Low Poly Arena'), findsOneWidget);
    expect(find.text('3 playing'), findsOneWidget);
  });

  webAppTest('a window resize sends the new rectangle', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    tester.view.physicalSize = const Size(1200, 800);
    await settle(tester);
    expect(rig.host.rects.last.width, 1200);
    expect(rig.host.rects.last.bottom, 800);
  });

  webAppTest('a scale change sends the rectangle again', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    tester.view.devicePixelRatio = 2;
    await settle(tester);
    expect(rig.host.rects.last.width, 450);
  });

  webAppTest('a dialog over the page hides the view, and closing it shows it', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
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
    expect(rig.host.calls.sublist(rig.host.calls.length - 2), [
      'visible true',
      'focus',
    ]);
  });

  webAppTest('another page over it leaves the game small, still open', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    unawaited(rig.router.push<void>('/'));
    await settle(tester);
    expect(rig.container.read(runningGameProvider)?.size, GameSize.small);
    expect(rig.host.calls, isNot(contains('close')));
    expect(rig.host.calls, isNot(contains('visible false')));
    expect(find.byKey(runningGamePageKey('c1', 'arena')), findsOneWidget);
    expect(rig.host.rects.last.width, lessThan(450));
  });

  webAppTest('Back to chat keeps the view open as a small window', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    await tester.tap(find.text('Back to chat'));
    await settle(tester);
    expect(rig.host.calls, isNot(contains('close')));
    expect(find.text('home'), findsOneWidget);
    expect(rig.container.read(runningGameProvider)?.size, GameSize.small);
    expect(rig.host.rects.last.width, lessThan(450));
  });

  webAppTest('Leave game closes the view and goes back', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    await tester.tap(find.text('Leave game'));
    await settle(tester);
    expect(rig.host.calls.last, 'close');
    expect(rig.container.read(runningGameProvider), isNull);
    expect(find.text('home'), findsOneWidget);
  });

  webAppTest('the page can ask to be left', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    rig.host.emit(WebAppEvent.left);
    await settle(tester);
    expect(rig.host.calls.last, 'close');
    expect(find.text('home'), findsOneWidget);
  });

  webAppTest('a narrow window still words the way out', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    tester.view.physicalSize = const Size(390, 800);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Back'));
    await settle(tester);
    expect(find.text('home'), findsOneWidget);
    expect(find.text('Low Poly Arena is running'), findsOneWidget);
  });

  webAppTest('tearing the tree down closes the view', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    await tester.pumpWidget(const SizedBox());
    expect(rig.host.calls.last, 'close');
  });

  webAppTest('a press on the page gives it the keyboard', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    rig.host.calls.clear();
    await tester.tapAt(const Offset(450, 400));
    await tester.pump();
    expect(rig.host.calls, ['focus']);
  });

  webAppTest('Escape does not leave the page', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text('Low Poly Arena'), findsOneWidget);
    expect(rig.host.calls, isNot(contains('close')));
  });

  webAppTest('a failed load shows an error with Retry, then a new ticket', (
    tester,
  ) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    rig.host.emit(WebAppEvent.failed);
    await settle(tester);
    expect(find.text('The page could not load.'), findsOneWidget);
    expect(rig.host.calls.last, 'close');
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(rig.server.sessions, 2);
    expect(
      rig.host.calls.where((c) => c.startsWith('open ')).last,
      contains('t=tk2'),
    );
  });

  webAppTest('a crashed page says so', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    rig.host.emit(WebAppEvent.crashed);
    await settle(tester);
    expect(find.text('The page stopped working.'), findsOneWidget);
  });

  webAppTest('full screen toggles its label', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    await tester.tap(find.bySemanticsLabel('Full screen'));
    await settle(tester);
    expect(find.bySemanticsLabel('Leave full screen'), findsOneWidget);
  });

  webAppTest('with no native view the page opens in the browser', (
    tester,
  ) async {
    final rig = WebAppRig(useHost: false);
    await rig.pump(tester);
    await rig.openPage(tester);
    expect(rig.launched.single.path, '/web-apps/arena/abc');
    expect(rig.launched.single.fragment, startsWith('t=tk1&'));
    expect(find.text('This app opened in your browser.'), findsOneWidget);
    await tester.tap(find.text('Open again'));
    await settle(tester);
    expect(rig.launched, hasLength(2));
    expect(rig.launched.last.fragment, startsWith('t=tk2&'));
  });

  webAppTest('a machine where the probe says no opens the browser', (
    tester,
  ) async {
    final rig = WebAppRig(host: FakeWebAppHost(canProbe: false));
    await rig.pump(tester);
    await rig.openPage(tester);
    expect(rig.launched, hasLength(1));
    expect(rig.host.calls, isEmpty);
  });

  webAppTest('a view that refuses the address falls back to the browser', (
    tester,
  ) async {
    final rig = WebAppRig(host: FakeWebAppHost(accepts: false));
    await rig.pump(tester);
    await rig.openPage(tester);
    expect(rig.launched, hasLength(1));
    expect(find.text('This app opened in your browser.'), findsOneWidget);
  });

  webAppTest('a refused session is a persistent error with Retry', (
    tester,
  ) async {
    final rig = WebAppRig(server: WebAppServer(sessionStatus: 403));
    await rig.pump(tester);
    await rig.openPage(tester);
    expect(find.text('You cannot open this app here.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(rig.host.calls, isEmpty);
  });

  webAppTest('a full room says so and never asks for a seat', (tester) async {
    final rig = WebAppRig(server: WebAppServer(playing: 12));
    await rig.pump(tester);
    await rig.openPage(tester);
    expect(find.text('This room is full right now.'), findsOneWidget);
    expect(rig.server.sessions, 0);
    expect(rig.host.calls, isEmpty);
  });

  webAppTest('a full room still seats a player who already holds a seat', (
    tester,
  ) async {
    final rig = WebAppRig(
      server: WebAppServer(playing: 12, players: const ['self', 'other']),
    );
    await rig.pump(tester);
    await rig.openPage(tester);
    expect(find.text('This room is full right now.'), findsNothing);
    expect(rig.server.sessions, 1);
  });

  webAppTest('switching account closes the page', (tester) async {
    final rig = WebAppRig();
    await rig.pump(tester);
    await rig.openPage(tester);
    final other = ProviderContainer(
      overrides: [webAppHostProvider.overrideWithValue(rig.host)],
    );
    addTearDown(other.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: other,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: rig.router,
        ),
      ),
    );
    await settle(tester);
    expect(rig.host.calls.last, 'close');
    expect(other.read(runningGameProvider), isNull);
    expect(find.byKey(runningGamePageKey('c1', 'arena')), findsNothing);
  });
}
