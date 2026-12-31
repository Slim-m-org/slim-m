// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Dock click reopens a hidden Mac window natively, so `window_manager`
/// reports only the focus and the port has to read it as the window coming back.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/close_behavior.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(WindowManagerDesktopWindowPort, List<DesktopWindowEventKind>)> hidden(
    DesktopPlatform platform,
  ) async {
    const channel = MethodChannel('window_manager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final port = WindowManagerDesktopWindowPort(platform: platform);
    final seen = <DesktopWindowEventKind>[];
    final sub = port.events.listen(seen.add);
    addTearDown(sub.cancel);
    await port.hide();
    await Future<void>.delayed(Duration.zero);
    seen.clear();
    return (port, seen);
  }

  test('macOS reads the focus of a hidden window as a show', () async {
    final (port, seen) = await hidden(DesktopPlatform.macOS);

    port.onWindowFocus();
    await Future<void>.delayed(Duration.zero);

    expect(port.hiddenByApp, isFalse);
    expect(seen, [DesktopWindowEventKind.show, DesktopWindowEventKind.focus]);
  });

  test('other desktops keep a hidden window hidden on a focus', () async {
    for (final platform in [DesktopPlatform.linux, DesktopPlatform.windows]) {
      final (port, seen) = await hidden(platform);

      port.onWindowFocus();
      await Future<void>.delayed(Duration.zero);

      expect(port.hiddenByApp, isTrue);
      expect(seen, [DesktopWindowEventKind.focus]);
    }
  });
}
