// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/upload_keep_alive');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Android shows the line and percent, then hides', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    final keepAlive = UploadKeepAlive(
      channel: channel,
      isAndroid: true,
      isIOS: false,
    );

    await keepAlive.show(text: 'Uploading 1 file, 45%', percent: 45);
    await keepAlive.show(text: 'Uploading 1 file');
    await keepAlive.hide();

    expect(calls.map((c) => c.method), ['show', 'show', 'hide']);
    expect(
        calls[0].arguments, {'text': 'Uploading 1 file, 45%', 'percent': 45});
    expect(calls[1].arguments, {'text': 'Uploading 1 file', 'percent': -1});
  });

  test('iOS holds one background task for the whole run', () async {
    var begun = 0;
    final ended = <int>[];
    final keepAlive = UploadKeepAlive(
      channel: channel,
      isAndroid: false,
      isIOS: true,
      beginIosTask: () async => ++begun,
      endIosTask: (id) async => ended.add(id),
    );

    await keepAlive.show(text: 'a', percent: 1);
    await keepAlive.show(text: 'a', percent: 2);
    await keepAlive.hide();
    await keepAlive.hide();
    await keepAlive.show(text: 'b');

    expect(begun, 2);
    expect(ended, [1]);
  });

  test('a host with no native side does nothing and never throws', () async {
    var touched = false;
    final keepAlive = UploadKeepAlive(
      channel: channel,
      isAndroid: false,
      isIOS: false,
      beginIosTask: () async {
        touched = true;
        return 1;
      },
    );
    await keepAlive.show(text: 'a');
    await keepAlive.hide();
    expect(touched, isFalse);
  });

  test('a native failure is swallowed', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'refused');
    });
    final keepAlive = UploadKeepAlive(
      channel: channel,
      isAndroid: true,
      isIOS: false,
    );
    await keepAlive.show(text: 'a');
    await keepAlive.hide();
  });
}
