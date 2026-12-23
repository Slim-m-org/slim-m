// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A game's full screen goes through the window's shared full screen hold: the chrome steps aside, a window that was already full screen is left as found, and the window ending it clears the button.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/features/voice/providers/fullscreen_video.dart';

import '../../desktop/support/desktop_shell_fixture.dart';
import '../../desktop/support/fake_desktop_window_port.dart';
import 'web_app_harness.dart';

WebAppRig _rig(FakeDesktopWindowPort port) => WebAppRig(
  extra: [
    desktopWindowShellProvider.overrideWith(
      (ref) => shellFor(port, active: true, frameless: true),
    ),
  ],
);

void main() {
  webAppTest('full screen holds the window and hides the app chrome', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort();
    final rig = _rig(port);
    await rig.pump(tester);
    await rig.openPage(tester);

    await tester.tap(find.bySemanticsLabel('Full screen'));
    await settle(tester);

    expect(port.fullScreen, isTrue);
    expect(rig.container.read(fullscreenVideoActiveProvider), isTrue);

    await tester.tap(find.bySemanticsLabel('Leave full screen'));
    await settle(tester);

    expect(port.fullScreen, isFalse);
    expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
  });

  webAppTest('a window already full screen is not asked again or left', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort()..fullScreen = true;
    final rig = _rig(port);
    await rig.pump(tester);
    await rig.openPage(tester);

    await tester.tap(find.bySemanticsLabel('Full screen'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Leave full screen'));
    await settle(tester);

    expect(port.fullScreenCalls, isEmpty);
    expect(port.fullScreen, isTrue);
  });

  webAppTest('the window leaving full screen puts the button back', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort();
    final rig = _rig(port);
    await rig.pump(tester);
    await rig.openPage(tester);
    await tester.tap(find.bySemanticsLabel('Full screen'));
    await settle(tester);

    port.emit(DesktopWindowEventKind.leaveFullScreen);
    await settle(tester);

    expect(find.bySemanticsLabel('Full screen'), findsOneWidget);
    expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
  });
}
