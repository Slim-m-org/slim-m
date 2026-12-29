// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the review of the game window found: it must end with the session, step
/// aside for what is drawn over it, and keep the keyboard where the player is.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/accounts/providers/account_host.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_app/src/features/auth/providers/client_floor.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_recheck.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/modules/providers/web_apps.dart';
import 'package:slimm_app/src/features/settings/providers/display_density.dart';
import 'package:slimm_app/src/widgets/animated_menu_portal.dart';
import 'package:slimm_app/src/widgets/bottom_surface.dart';
import 'package:slimm_app/src/widgets/covers_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_platform/testing.dart';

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

class _Mismatch extends ServerIdentityChange {
  @override
  Future<IdentityMismatch?> build() async => null;

  void appear() => state = const AsyncData(IdentityMismatch(null));
}

class _Host extends AccountHost {
  _Host()
    : super(
        store: AccountStore(InMemoryKeyStore()),
        createContainer: (_) => throw UnimplementedError(),
        startServices: (_) async {},
        onActivate: (_) async {},
        readSession: (_) async => true,
        signOutRuntime: (_, {deleteTrial = false}) async => true,
      );

  AccountRuntime? on;

  @override
  AccountRuntime? get active => on;

  void show(AccountRuntime? runtime) {
    on = runtime;
    notifyListeners();
  }
}

void main() {
  group('the game ends with what it belongs to', () {
    webAppTest(
      'signing out closes it, so it never shows on the sign-in screen',
      (tester) async {
        final rig = WebAppRig();
        await rig.pump(tester);
        await rig.openPage(tester);
        expect(rig.container.read(runningGameProvider), isNotNull);
        rig.session.set(null);
        await settle(tester);
        expect(rig.container.read(runningGameProvider), isNull);
        expect(rig.host.calls.last, 'close');
      },
    );

    webAppTest('leaving the screen as an account ends it for good', (
      tester,
    ) async {
      final host = _Host();
      final rig = WebAppRig(
        extra: [accountHostProvider.overrideWithValue(host)],
      );
      await rig.pump(tester);
      host.show(
        AccountRuntime(
          AccountSlot(chooseServer: (_, _) => throw UnimplementedError()),
          rig.container,
        ),
      );
      await rig.openPage(tester);
      expect(rig.container.read(runningGameProvider), isNotNull);
      host.show(null);
      await settle(tester);
      expect(rig.container.read(runningGameProvider), isNull);
      host.dispose();
    });

    webAppTest('a server whose key changed closes it', (tester) async {
      final rig = WebAppRig(
        extra: [serverIdentityChangeProvider.overrideWith(_Mismatch.new)],
      );
      await rig.pump(tester);
      await rig.openPage(tester);
      rig.container.listen(serverIdentityChangeProvider, (_, _) {});
      (rig.container.read(serverIdentityChangeProvider.notifier) as _Mismatch)
          .appear();
      await settle(tester);
      expect(rig.container.read(runningGameProvider), isNull);
    });

    webAppTest('a client the server refuses is a cover for the game', (
      tester,
    ) async {
      final rig = WebAppRig(
        extra: [
          clientFloorProvider.overrideWith((ref) async => ClientFloor.tooOld),
        ],
      );
      await rig.pump(tester);
      await rig.openPage(tester);
      expect(rig.container.read(gameCoveredProvider), isTrue);
      expect(rig.host.calls, isNot(contains('visible true')));
    });

    webAppTest('losing the channel closes it', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      rig.server.listStatus = 403;
      rig.container.invalidate(webAppsProvider('c1'));
      await settle(tester);
      expect(rig.container.read(runningGameProvider), isNull);
    });
  });

  group('what is drawn over the game', () {
    webAppTest('a real menu surface hides the native view while it is up', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      final controller = AnimatedMenuController();
      final overlay =
          rig.router.routerDelegate.navigatorKey.currentState!.overlay!;
      final entry = OverlayEntry(
        builder: (_) => AnimatedMenuSurface(
          controller: controller,
          child: const SizedBox(width: 40, height: 40),
        ),
      );
      overlay.insert(entry);
      await settle(tester);
      expect(rig.host.calls.last, 'visible false');
      entry
        ..remove()
        ..dispose();
      await settle(tester);
      expect(rig.host.calls, contains('visible true'));
    });

    webAppTest(
      'a page that is not a route hides it, as a full screen video does',
      (tester) async {
        final rig = WebAppRig();
        await _small(tester, rig);
        unawaited(
          rig.router.routerDelegate.navigatorKey.currentState!.push<void>(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const CoversPage(child: ColoredBox(color: Colors.black)),
            ),
          ),
        );
        await settle(tester);
        expect(rig.host.calls.last, 'visible false');
      },
    );

    webAppTest('a sheet that was up before the game started does not hide it', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      unawaited(
        showModalBottomSheet<void>(
          context: rig.router.routerDelegate.navigatorKey.currentContext!,
          builder: (_) => const SizedBox(height: 100, child: Text('thread')),
        ),
      );
      await settle(tester);
      await rig.openPage(tester);
      expect(rig.container.read(gameCoveredProvider), isFalse);
      expect(rig.host.calls.last, anyOf('visible true', 'focus'));
    });

    webAppTest('the small window rests above what stands at the bottom', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(
        tester,
        home: const Align(
          alignment: Alignment.bottomCenter,
          child: BottomSurface(child: SizedBox(width: 900, height: 150)),
        ),
      );
      await rig.openPage(tester);
      await tester.tap(find.text('Back to chat'));
      await settle(tester);
      expect(_pageRect(tester).bottom, lessThanOrEqualTo(700 - 150));
    });

    webAppTest('the small window rests above the on-screen keyboard', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await settle(tester);
      expect(_pageRect(tester).bottom, lessThanOrEqualTo(700 - 300));
    });
  });

  group('leaving and coming back', () {
    webAppTest('Back leaves a game that never started', (tester) async {
      final rig = WebAppRig(server: WebAppServer(playing: 12));
      await rig.pump(tester);
      await rig.openPage(tester);
      expect(find.text('This room is full right now.'), findsOneWidget);
      await tester.tap(find.text('Back to chat'));
      await settle(tester);
      expect(rig.container.read(runningGameProvider), isNull);
    });

    webAppTest('a link to a game that is off here says so', (tester) async {
      final rig = WebAppRig(server: WebAppServer(sessionStatus: 404));
      await rig.pump(tester);
      await rig.openPage(tester, 'chess');
      expect(
        find.text('This app is not available in this channel.'),
        findsOneWidget,
      );
      expect(rig.container.read(runningGameProvider), isNotNull);
    });

    webAppTest('a game ending itself refreshes the count on its card', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      final before = rig.server.lists;
      await tester.tap(find.bySemanticsLabel('Leave game'));
      await settle(tester);
      expect(rig.server.lists, greaterThan(before));
    });
  });

  group('the small window as it is moved', () {
    webAppTest('a drag follows the pointer at 130% interface scale', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final rig = WebAppRig();
      await _small(tester, rig);
      await tester.runAsync(
        () =>
            rig.container.read(uiScaleControllerProvider.notifier).select(130),
      );
      await settle(tester);
      final before = _pageRect(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(_title)),
      );
      await gesture.moveBy(const Offset(-130, -65));
      await gesture.up();
      await settle(tester);
      expect(_pageRect(tester).topLeft.dx, closeTo(before.left - 130, 1));
      expect(_pageRect(tester).topLeft.dy, closeTo(before.top - 65, 1));
    });
  });

  group('the keyboard', () {
    webAppTest('a small game that shows again does not take it from the chat', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      rig.host.calls.clear();
      unawaited(
        showDialog<void>(
          context: rig.router.routerDelegate.navigatorKey.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Sure?')),
        ),
      );
      await settle(tester);
      Navigator.of(tester.element(find.text('Sure?'))).pop();
      await settle(tester);
      expect(rig.host.calls, contains('visible true'));
      expect(rig.host.calls, isNot(contains('focus')));
    });

    webAppTest('a press outside a small game gives the keyboard back', (
      tester,
    ) async {
      final rig = WebAppRig();
      await _small(tester, rig);
      await tester.tapAt(const Offset(20, 300));
      await settle(tester);
      expect(rig.host.calls, contains('release'));
    });

    webAppTest('a press outside a full game does not release it', (
      tester,
    ) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);
      expect(rig.host.calls, isNot(contains('release')));
    });
  });

  group('the full header', () {
    webAppTest('fits a 320 wide phone at the largest text', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await rig.openPage(tester);
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('Leave game'), findsOneWidget);
    });

    webAppTest('Tab reaches it', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      await rig.openPage(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await settle(tester);
      final focused = FocusManager.instance.primaryFocus?.context;
      expect(focused, isNotNull);
      expect(
        find.ancestor(
          of: find.byElementPredicate((e) => e == focused),
          matching: find.byKey(const Key('web-app-header')),
        ),
        findsOneWidget,
      );
    });
  });

  group('the slim bar', () {
    webAppTest('the chat leaves room for it while it shows', (tester) async {
      final rig = WebAppRig();
      await rig.pump(tester);
      tester.view.physicalSize = const Size(400, 800);
      await rig.openPage(tester);
      expect(rig.container.read(gameBarReserveProvider), 0);
      await tester.tap(find.text('Back'));
      await settle(tester);
      expect(rig.container.read(gameBarReserveProvider), gameBarReserve);
      await tester.tap(find.bySemanticsLabel('Leave game'));
      await settle(tester);
      expect(rig.container.read(gameBarReserveProvider), 0);
    });
  });
}
