// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share of the app's own window ends before that window leaves the screen, and nothing else does.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/desktop/close_behavior.dart';
import 'package:slimm_app/src/desktop/desktop_window_controller.dart';
import 'package:slimm_app/src/desktop/own_window_share_guard.dart';
import 'package:slimm_app/src/desktop/window_geometry_store.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';

import '../features/voice/voice_controller_harness.dart';
import 'support/fake_desktop_window_port.dart';

void main() {
  final harness = VoiceHarness();

  tearDown(harness.dispose);

  group('the guard on a call', () {
    late FakeSession session;
    late OwnWindowShareGuard guard;
    late VoiceController call;

    Future<void> shareFrom(FakeSession fake, {required bool own}) async {
      session = fake..sharesOwnWindow = own;
      call = harness.controllerWith(session, voiceApi());
      await call.join('channel-1');
      await call.share.setScreenShare(true, sourceId: 'window:7');
      guard = OwnWindowShareGuard(
        share: () => call.share,
        timeout: const Duration(milliseconds: 50),
      );
    }

    test('ends a share of the own window and says why', () async {
      await shareFrom(FakeSession(), own: true);
      expect(call.state.screenSharing, isTrue);

      await guard.beforeLeavingScreen();

      expect(session.endOwnWindowShareCalls, 1);
      expect(call.state.screenSharing, isFalse);
      expect(call.state.error, contains('hidden'));
    });

    test('leaves a share of a screen or another window running', () async {
      await shareFrom(FakeSession(), own: false);

      await guard.beforeLeavingScreen();

      expect(session.endOwnWindowShareCalls, 0);
      expect(call.state.screenSharing, isTrue);
      expect(call.state.error, isNull);
    });

    test('goes on after the timeout when the share will not end', () async {
      final fake = FakeSession()..endOwnWindowGate = Completer<void>();
      await shareFrom(fake, own: true);

      await guard.beforeLeavingScreen();

      expect(fake.endOwnWindowShareCalls, 1);
      fake.endOwnWindowGate!.complete();
    });

    test('tells the share watch when the window leaves and returns', () async {
      await shareFrom(FakeSession(), own: false);

      guard.onScreenChanged(false);
      guard.onScreenChanged(true);

      expect(session.windowHiddenValues, [true, false]);
    });

    test('follows the app going hidden with no minimize event', () async {
      await shareFrom(FakeSession(), own: false);
      final windowPort = FakeDesktopWindowPort();
      final lifecycle = AppLifecycleNotifier(
        mobile: false,
        windowEvents: windowPort.events,
      );
      final container = ProviderContainer(
        overrides: [appLifecycleProvider.overrideWith((_) => lifecycle)],
      );
      addTearDown(container.dispose);
      final watch = guard.follow(container);
      addTearDown(watch.close);
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.inactive);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.hidden);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);

      expect(session.windowHiddenValues, [false, true, false]);
    });

    test('with no call there is nothing to end', () async {
      final idle = OwnWindowShareGuard(share: () => null);

      await idle.beforeLeavingScreen();
      idle.onScreenChanged(false);
    });
  });

  group('the window controller', () {
    late FakeDesktopWindowPort port;
    late DesktopWindowController controller;
    late List<String> log;

    Future<void> build({
      DesktopPlatform platform = DesktopPlatform.windows,
      bool trayAvailable = true,
    }) async {
      SharedPreferences.setMockInitialValues({});
      port = FakeDesktopWindowPort();
      log = [];
      controller = DesktopWindowController(
        port: port,
        store: WindowGeometryStore(await SharedPreferences.getInstance()),
        platform: platform,
        trayAvailable: () async => trayAvailable,
        beforeLeavingScreen: () async => log.add(
          'end share (hidden ${port.hideCalls}, min ${port.minimizeCalls})',
        ),
      )..start();
      addTearDown(controller.dispose);
    }

    test(
      'closing to the tray ends the share before the window hides',
      () async {
        await build();

        await controller.requestClose();

        expect(log, ['end share (hidden 0, min 0)']);
        expect(port.hideCalls, 1);
      },
    );

    test('minimizing ends the share before the window minimizes', () async {
      await build();

      await controller.minimize();

      expect(log, ['end share (hidden 0, min 0)']);
      expect(port.minimizeCalls, 1);
    });

    test('a close with no tray minimizes, after ending the share', () async {
      await build(platform: DesktopPlatform.linux, trayAvailable: false);

      await controller.requestClose();

      expect(log, ['end share (hidden 0, min 0)']);
      expect(port.minimizeCalls, 1);
      expect(port.hideCalls, 0);
    });

    test('the tray hide ends the share first', () async {
      await build();

      await controller.hide();

      expect(log, ['end share (hidden 0, min 0)']);
      expect(port.hideCalls, 1);
    });

    test('a failing guard never keeps the window on screen', () async {
      await build();
      final failing = DesktopWindowController(
        port: port,
        store: WindowGeometryStore(await SharedPreferences.getInstance()),
        platform: DesktopPlatform.windows,
        trayAvailable: () async => true,
        beforeLeavingScreen: () async => throw StateError('no call'),
      );

      await failing.requestClose();

      expect(port.hideCalls, 1);
    });
  });
}
