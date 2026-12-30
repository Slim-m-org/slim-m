// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The tray's Show/Hide and Preferences bring a minimised window back, as a
/// click on the icon does. A minimised window still answers "visible" on
/// Windows and Linux, so that answer alone cannot decide between the two.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/tray/desktop_tray_controller.dart';

import '../features/voice/voice_controller_harness.dart';
import 'support/fake_desktop_window_port.dart';

const _channel = MethodChannel('tray_manager');

Future<void> _fromTray(String method, [Object? arguments]) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  /// A window minimised by its own button, then [act] on the running tray.
  Future<FakeDesktopWindowPort> minimisedThen(
    Future<void> Function(int Function(String label) idOf) act,
  ) async {
    final harness = VoiceHarness();
    harness.controllerWith(FakeSession(), voiceApi());
    addTearDown(harness.dispose);
    var items = const <Object?>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'setContextMenu') {
        items = ((call.arguments as Map)['menu'] as Map)['items'] as List;
      }
      return true;
    });
    final port = FakeDesktopWindowPort()
      ..minimized = true
      ..visible = true;
    final controller = DesktopTrayController(
      port: port,
      container: harness.container,
      windows: true,
    );
    await controller.start();
    addTearDown(controller.dispose);
    await act(
      (label) =>
          items.cast<Map<Object?, Object?>>().firstWhere(
                (i) => i['label'] == label,
              )['id']!
              as int,
    );
    await pumpEventQueue();
    return port;
  }

  test('control: a click on the icon restores the window', () async {
    final port = await minimisedThen((_) => _fromTray('onTrayIconMouseDown'));
    expect(port.restoreCalls, 1);
    expect(port.focusCalls, 1);
  });

  test('Show/Hide brings a minimised window back at the first press', () async {
    final port = await minimisedThen(
      (idOf) =>
          _fromTray('onTrayMenuItemClick', {'id': idOf('Show/Hide slim-m')}),
    );
    expect(port.hideCalls, 0, reason: 'nothing was on screen to hide');
    expect(port.restoreCalls, 1);
  });

  test('Preferences brings a minimised window back', () async {
    final port = await minimisedThen(
      (idOf) => _fromTray('onTrayMenuItemClick', {'id': idOf('Preferences')}),
    );
    expect(port.restoreCalls, 1);
  });
}
