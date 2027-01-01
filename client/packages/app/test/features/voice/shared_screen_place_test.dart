// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which monitor the app stands on, against the one being shared.
library;

import 'dart:ui' show Size;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/shared_screen_place.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../screen_overlay/overlay_rig.dart';

const _left = OverlayMonitor(
  x: 0,
  y: 0,
  width: 1920,
  height: 1080,
  primary: true,
  name: 'DP-1',
  deviceIndex: 4,
);
const _right = OverlayMonitor(
  x: 1920,
  y: 0,
  width: 1920,
  height: 1080,
  primary: false,
  name: 'DP-2',
  deviceIndex: 7,
);
const _wide = OverlayMonitor(
  x: 1920,
  y: 0,
  width: 3440,
  height: 1440,
  primary: false,
  name: 'DP-3',
);

/// [_left] and [_right] after they swapped sides.
const _swapped = [
  OverlayMonitor(
    x: 1920,
    y: 0,
    width: 1920,
    height: 1080,
    primary: true,
    name: 'DP-1',
  ),
  OverlayMonitor(
    x: 0,
    y: 0,
    width: 1920,
    height: 1080,
    primary: false,
    name: 'DP-2',
  ),
];

/// The place watch beside the real overlay controller, which lives as long as the session.
class _Rig {
  _Rig({
    int app = 0,
    PortalMonitor? portal,
    bool windows = false,
    int displays = 2,
    ShareHost host = ShareHost.desktop,
    List<OverlayMonitor> monitors = const [_left, _right],
    ScreenShareSource? source,
  }) : count = displays {
    session = OverlayRig(
      allow: false,
      portal: portal,
      windows: windows,
      monitors: monitors,
      source: source,
      overrides: [
        shareHostProvider.overrideWithValue(host),
        displayCountProvider.overrideWithValue(() => count),
      ],
    );
    desktop.appMonitorIndex = app;
  }

  int count;
  late final OverlayRig session;

  FakeOverlay get desktop => session.overlay;
  ProviderContainer get container => session.container;

  ProviderSubscription<SharedScreenPlace> listen() =>
      container.listen(sharedScreenPlaceProvider, (_, _) {});

  SharedScreenPlace get place => container.read(sharedScreenPlaceProvider);
}

const _onLeft = (x: 0, y: 0, width: 1920, height: 1080);
const _onRight = (x: 1920, y: 0, width: 1920, height: 1080);

/// Riverpod rebuilds and disposes on a zero timer, which a bare pump never fires.
const _turn = Duration(milliseconds: 1);

/// Past the next look at where the app is, and what it sets off.
Future<void> _ticks(WidgetTester tester) async {
  await tester.pump(_turn);
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(_turn);
}

void main() {
  test('the rule: only a monitor that is named decides', () {
    SharedScreenPlace place({int? app = 0, int? shared}) =>
        placeOfSharedScreen(2, app: app, shared: shared);
    expect(place(shared: 0), SharedScreenPlace.here);
    expect(place(shared: 1), SharedScreenPlace.elsewhere);
    expect(place(), SharedScreenPlace.unknown);
    expect(place(app: null, shared: 1), SharedScreenPlace.unknown);
    expect(place(app: 5, shared: 1), SharedScreenPlace.unknown);
  });

  testWidgets('a region of the wide monitor the app is on is not the other one', (
    tester,
  ) async {
    // KDE's chooser gives a region a size but no position; this one is 16:9 like DP-1.
    localShareCapturedSize.value = (width: 2560, height: 1440);
    addTearDown(() => localShareCapturedSize.value = null);
    final rig = _Rig(app: 1, monitors: const [_left, _wide])..listen();
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.unknown);
    rig.container.dispose();
  });

  testWidgets('a phone shares the screen the app is on, a browser cannot say', (
    tester,
  ) async {
    final phone = _Rig(host: ShareHost.phone);
    addTearDown(phone.container.dispose);
    expect(phone.place, SharedScreenPlace.here);
    final browser = _Rig(host: ShareHost.browser);
    addTearDown(browser.container.dispose);
    expect(browser.place, SharedScreenPlace.unknown);
    await tester.pump(_turn);
  });

  testWidgets('with one monitor there is nothing to ask', (tester) async {
    final rig = _Rig(displays: 1);
    addTearDown(rig.container.dispose);
    expect(rig.place, SharedScreenPlace.here);
    await tester.pump(_turn);
  });

  testWidgets('the app moved onto the shared monitor is noticed', (
    tester,
  ) async {
    final rig = _Rig(portal: _onRight)..listen();
    expect(rig.place, SharedScreenPlace.unknown, reason: 'never a guess');
    await tester.pump();
    expect(rig.place, SharedScreenPlace.elsewhere);
    rig.desktop.appMonitorIndex = 1;
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.here);
    rig.container.dispose();
  });

  testWidgets('a monitor plugged in where the shared one stood is not it', (
    tester,
  ) async {
    final rig = _Rig(displays: 1, portal: _onLeft, monitors: const [_left])
      ..listen();
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.here);
    rig.count = 2;
    tester.view.physicalSize = const Size(800, 700);
    addTearDown(tester.view.reset);
    rig.session.changeDisplays(_swapped);
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.here, reason: 'DP-1 moved right');
    rig.desktop.appMonitorIndex = 1;
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.elsewhere);
    rig.container.dispose();
  });

  testWidgets('the shared monitor keeps its name when the layout moves', (
    tester,
  ) async {
    final rig = _Rig(portal: _onRight)..listen();
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.elsewhere);
    // The portal still says 1920,0, where DP-1 stands now.
    rig.session.changeDisplays(_swapped);
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.elsewhere);
    rig.desktop.appMonitorIndex = 1;
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.here);
    rig.container.dispose();
  });

  testWidgets('so it does when no preview was open during the change', (
    tester,
  ) async {
    final rig = _Rig(portal: _onRight, app: 1);
    final preview = rig.listen();
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.here);
    preview.close();
    await _ticks(tester);
    rig.session.changeDisplays(_swapped);
    await _ticks(tester);
    rig.listen();
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.here);
    rig.container.dispose();
  });

  testWidgets('the monitors are read once per layout, not every second', (
    tester,
  ) async {
    final rig = _Rig(portal: _onRight)..listen();
    await _ticks(tester);
    final asked = rig.desktop.supportAsked;
    for (var i = 0; i < 5; i++) {
      await _ticks(tester);
    }
    expect(rig.desktop.supportAsked, asked);
    rig.session.changeDisplays(_swapped);
    await _ticks(tester);
    expect(rig.desktop.supportAsked, asked + 1);
    rig.container.dispose();
  });

  testWidgets('a desktop that names no monitor leaves two alike unknown', (
    tester,
  ) async {
    final rig = _Rig()..listen();
    await tester.pump();
    expect(rig.place, SharedScreenPlace.unknown);
    rig.session.changeDisplays(const []);
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.unknown);
    rig.container.dispose();
  });

  testWidgets('on Windows the chosen source names the monitor', (tester) async {
    final rig = _Rig(
      windows: true,
      source: const ScreenShareSource(id: '7', name: 'Screen 2'),
    );
    rig.session.voice.share.lastShareSourceId = '7';
    rig.listen();
    await tester.pump();
    expect(rig.place, SharedScreenPlace.elsewhere);
    rig.desktop.appMonitorIndex = 1;
    await _ticks(tester);
    expect(rig.place, SharedScreenPlace.here);
    rig.container.dispose();
  });
}
