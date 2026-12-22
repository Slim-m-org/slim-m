// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/notification_settings');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('asks native to open the page and reports the answer', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });

    final opened = await NotificationSettingsChannel(
      channel: channel,
      supported: true,
    ).open();

    expect(opened, isTrue);
    expect(calls.single.method, 'open');
  });

  test('nothing answering reads as not opened, never a throw', () async {
    expect(
      await NotificationSettingsChannel(
        channel: channel,
        supported: true,
      ).open(),
      isFalse,
    );
  });

  test('an unsupported host never calls out', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => true);
    expect(
      await NotificationSettingsChannel(
        channel: channel,
        supported: false,
      ).open(),
      isFalse,
    );
  });
}
