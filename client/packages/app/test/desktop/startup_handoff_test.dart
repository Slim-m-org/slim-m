// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small-splash-then-handoff sequence added by decision 0012's
/// superseding section: [shell.applyInitialGeometry] sizes and
/// centers the window before the very first frame, [shell.lockSplashChrome]
/// disables resize and hides the Linux title bar once that frame is up, and
/// [shell.prepareHandoff]/[shell.revealAfterHandoff]
/// swap the window to the real saved geometry once bootstrap finishes - all
/// driven against a fake port, per decision 0012's own rule that this class
/// of logic stays automatable with no real display involved.
///
/// [applyInitialGeometry] and [lockSplashChrome] are deliberately two
/// methods, not one, and this file tests them separately for that reason:
/// an Xvfb+fluxbox reproduction showed the window mapping at the native
/// 1280x720 default instead of the splash size when resizing-off and the
/// title bar hide ran before the window was ever shown - see both methods'
/// own doc comments and `main.dart`'s.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/desktop/close_behavior.dart';
import 'package:slimm_app/src/desktop/desktop_window_controller.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/desktop/startup_state.dart';
import 'package:slimm_app/src/desktop/window_geometry.dart';
import 'package:slimm_app/src/desktop/window_geometry_store.dart';

import 'support/fake_desktop_window_port.dart';
import 'support/desktop_shell_fixture.dart';

ProviderContainer _container() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

late DesktopWindowShell shell;

void main() {
  setUp(() => shell = shellFor(null));
  setUp(() {});

  testWidgets('applyInitialGeometry sizes and centers the window at the '
      'fixed splash size, and touches neither resizing nor the title bar', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);

    await shell.applyInitialGeometry();

    expect(port.lastSize, DesktopWindowShell.splashWindowSize);
    expect(port.centerCalls, 1);
    expect(port.lastResizable, isNull);
    expect(port.hideTitleBarCalls, 0);
    expect(shell.frameless, isFalse);
  });

  testWidgets('lockSplashChrome locks resizing and hides the Linux title '
      'bar, once the splash is already up', (tester) async {
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);

    await shell.lockSplashChrome();

    expect(port.lastResizable, isFalse);
    expect(port.hideTitleBarCalls, 1);
    expect(shell.frameless, isTrue);
  });

  testWidgets('a title bar that could not be hidden brings the Linux system '
      'one back, since the window is born without it', (tester) async {
    final port = FakeDesktopWindowPort()
      ..hideTitleBarError = StateError('hung');
    shell = shellFor(port);

    await shell.lockSplashChrome();

    expect(shell.frameless, isFalse);
    expect(port.showTitleBarCalls, 1);
  });

  testWidgets('on Windows the native title bar stays hidden past the '
      'handoff, so only the frameless bar shows', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    shell = shellFor(shell.port, chrome: DesktopPlatform.windows);

    await shell.lockSplashChrome();
    expect(port.hideTitleBarCalls, 1);
    expect(shell.frameless, isTrue);

    await shell.prepareHandoff(_container());
    expect(port.showTitleBarCalls, 0);
    expect(shell.frameless, isTrue);
  });

  testWidgets('macOS keeps its native title bar through the splash', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    shell = shellFor(shell.port, chrome: DesktopPlatform.macOS);

    await shell.lockSplashChrome();
    await shell.prepareHandoff(_container());

    expect(port.hideTitleBarCalls, 0);
    expect(port.showTitleBarCalls, 0);
  });

  /// AppKit ends the app when its only window is ordered out, so the start
  /// must resize it in place.
  testWidgets('macOS never hides the only window at the start', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final port = FakeDesktopWindowPort();
    shell = shellFor(port, chrome: DesktopPlatform.macOS);
    tester.view.physicalSize = const Size(360, 232);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await shell.prepareHandoff(_container());

    expect(port.hideCalls, 0);
    expect(port.lastSize, WindowGeometry.fallback.windowedSize);

    var done = false;
    unawaited(shell.revealAfterHandoff().then((_) => done = true));
    final size = WindowGeometry.fallback.windowedSize;
    tester.view.physicalSize = Size(size.width, size.height - 28);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    expect(done, isTrue, reason: 'the title bar is not part of the view');
    expect(port.hideCalls, 0);
  });

  testWidgets('prepareHandoff hides the window, unlocks resizing, and falls '
      'back to the default geometry with nothing saved yet', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    final container = _container();

    await shell.prepareHandoff(container);

    expect(port.hideCalls, 1);
    expect(port.lastResizable, isTrue);
    expect(port.lastSize, WindowGeometry.fallback.windowedSize);
    expect(port.centerCalls, 1);
    expect(port.maximizeCalls, 0);
  });

  testWidgets('prepareHandoff leaves the window alone until the splash is '
      'mapped - regression test for a loaded host where bootstrap beat the '
      'first frame and X created the window at the real size, never showing '
      'the splash', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    var mapped = false;
    shell = shellFor(
      shell.port,
      probe: () async => mapped ? Duration.zero : null,
    );
    final container = _container();

    final handoff = shell.prepareHandoff(container);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(port.hideCalls, 0);
    expect(port.lastSize, isNull);

    mapped = true;
    await tester.pump(const Duration(milliseconds: 100));
    await handoff;

    expect(port.hideCalls, 1);
    expect(port.lastSize, WindowGeometry.fallback.windowedSize);
  });

  testWidgets('prepareHandoff fades the splash out before the window hides', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    final container = _container();

    final handoff = shell.prepareHandoff(
      container,
      fadeOut: const Duration(milliseconds: 180),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(container.read(startupLeavingProvider), isTrue);
    expect(port.hideCalls, 0, reason: 'still fading');

    await tester.pump(const Duration(milliseconds: 100));
    await handoff;

    expect(port.hideCalls, 1);
  });

  testWidgets('prepareHandoff keeps a late-mapped splash up for the full '
      'floor, measured from the map and not from bootstrap', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    var mapped = false;
    shell = shellFor(
      shell.port,
      probe: () async => mapped ? Duration.zero : null,
    );
    final container = _container();

    final handoff = shell.prepareHandoff(
      container,
      splashFloor: const Duration(milliseconds: 900),
    );
    await tester.pump(const Duration(seconds: 3));
    mapped = true;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 700));

    expect(port.hideCalls, 0);

    await tester.pump(const Duration(milliseconds: 200));
    await handoff;

    expect(port.hideCalls, 1);
  });

  testWidgets('prepareHandoff restores a saved maximized run state', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      windowGeometryPreferenceKey: jsonEncode(
        const WindowGeometry(
          windowedSize: WindowSize(width: 1400, height: 900),
          runState: WindowRunState.maximized,
        ).toJson(),
      ),
    });
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    final container = _container();

    await shell.prepareHandoff(container);

    expect(port.hideCalls, 1);
    expect(port.lastSize, const WindowSize(width: 1400, height: 900));
    expect(port.maximizeCalls, 1);
  });

  testWidgets('revealAfterHandoff shows the window again once the real UI '
      'has had a frame to paint', (tester) async {
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);

    final reveal = shell.revealAfterHandoff();

    // Flushes show()'s own microtask before the pump that satisfies the endOfFrame wait after it (a real host runs both on its own).
    await Future<void>.value();
    await tester.pump();
    await reveal;

    expect(port.showCalls, 1);
  });

  testWidgets('revealAfterHandoff shows the window without ever waiting on '
      'a frame while it is still hidden - regression test for the v0.61.0 '
      'handoff timeout, where a hidden window never receives a frame at '
      'all, so waiting on one before show() could only ever time out', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort()..visible = false;
    shell = shellFor(port);

    final reveal = shell.revealAfterHandoff();

    // Only a microtask turn runs here, never a pumped frame - a real hidden window never gets one either.
    await Future<void>.value();
    expect(port.showCalls, 1);

    // Lets the trailing, now non-gating, frame wait resolve normally so nothing is left pending.
    await tester.pump();
    await reveal;
  });

  testWidgets('nothing is persisted while the splash is up; once the final '
      'geometry is applied a real size is, and a splash-sized one never is - '
      'regression test for the client-v0.58.0 splash-geometry bug', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = WindowGeometryStore(await SharedPreferences.getInstance());
    final port = FakeDesktopWindowPort();
    shell = shellFor(port);
    shell = shellFor(shell.port, position: () => true);
    final container = _container();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    unawaited(shell.registerListenersAndTray(container));
    await tester.pump(const Duration(seconds: 6));
    port.bounds = const WindowRect(x: 45, y: 45, width: 360, height: 260);
    port.emit(DesktopWindowEventKind.resize);
    await tester.pump(desktopGeometryDebounce);
    expect(store.read(), isNull, reason: 'the splash is still up');

    await shell.prepareHandoff(container);
    await tester.pump();
    port.emit(DesktopWindowEventKind.resize);
    await tester.pump(desktopGeometryDebounce);
    expect(
      store.read(),
      isNull,
      reason: 'a splash-sized window is never saved, even once enabled',
    );

    port.bounds = const WindowRect(x: 100, y: 100, width: 900, height: 650);
    port.emit(DesktopWindowEventKind.resize);
    await tester.pump(desktopGeometryDebounce);

    final saved = store.read();
    expect(saved, isNotNull, reason: 'persisted before the reveal settles');
    expect(saved!.windowedSize, const WindowSize(width: 900, height: 650));
  });

  /// The owner's report, twice: a desktop window opening on the phone
  /// layout. Measured on their KDE Wayland session, one launch in three
  /// built the real UI at the splash's own logical width, because the
  /// ready flip raced the compositor's metrics. `main.dart` now reveals
  /// first and flips second, and this is the comparison that decides when
  /// the view has caught up.
  test('the view has caught up only when it reports the applied size', () {
    const target = WindowSize(width: 1280, height: 720);

    expect(viewMatchesSize(const Size(1280, 720), target), isTrue);
    expect(
      viewMatchesSize(const Size(360, 388), target),
      isFalse,
      reason: 'the splash size is exactly the case this exists to catch',
    );
  });

  /// A compositor converts through physical pixels and a fractional device
  /// pixel ratio, so a window that is exactly right can still report
  /// 1279.9998; an exact match would wait out the whole timeout there.
  test('a sub-pixel rounding difference still counts as caught up', () {
    const target = WindowSize(width: 1280, height: 720);

    expect(viewMatchesSize(const Size(1279.9998, 720.0002), target), isTrue);
    expect(viewMatchesSize(const Size(1277, 720), target), isFalse);
  });

  test('no view at all is not a match, so the wait keeps asking', () {
    expect(
      viewMatchesSize(null, const WindowSize(width: 1280, height: 720)),
      isFalse,
    );
  });

  testWidgets(
    'a maximized handoff does not finish while the view still '
    'reports the splash width - the real UI must not build at the splash width',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        windowGeometryPreferenceKey: jsonEncode(
          const WindowGeometry(
            windowedSize: WindowSize(width: 1400, height: 900),
            runState: WindowRunState.maximized,
          ).toJson(),
        ),
      });
      final port = FakeDesktopWindowPort();
      shell = shellFor(port);
      await shell.prepareHandoff(_container());
      tester.view.physicalSize = const Size(360, 387);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var done = false;
      unawaited(shell.revealAfterHandoff().then((_) => done = true));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      expect(done, isFalse, reason: 'still at the splash width');

      tester.view.physicalSize = const Size(1920, 1080);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      expect(done, isTrue);
    },
  );

  test('viewHasLeftSplash looks at width only', () {
    expect(viewHasLeftSplash(const Size(360, 387)), isFalse);
    expect(viewHasLeftSplash(const Size(1920, 1080)), isTrue);
    expect(viewHasLeftSplash(null), isFalse);
  });
}
