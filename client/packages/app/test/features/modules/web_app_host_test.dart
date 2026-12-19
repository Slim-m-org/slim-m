// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The native web app host (decision 0149) has one owner at a time: a page on
/// its way out cannot close, move or show the view of the page that replaced it.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];
  late NativeWebAppHost host;

  setUp(() {
    calls.clear();
    const channel = MethodChannel(NativeWebAppHost.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return call.method == 'open' ? true : null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    host = NativeWebAppHost();
  });

  test(
    'an old owner cannot close the view of the one that replaced it',
    () async {
      final old = Object();
      final next = Object();
      await host.open(old, 'https://s.example/a');
      await host.open(next, 'https://s.example/b');
      calls.clear();
      await host.close(old);
      await host.visible(old, true);
      await host.focus(old);
      await host.bounds(old, const Rect.fromLTWH(0, 0, 10, 10), 1);
      expect(calls, isEmpty);
      await host.close(next);
      expect(calls, ['close']);
    },
  );

  test(
    'a closed host ignores a second close and a refused open frees it',
    () async {
      final owner = Object();
      await host.open(owner, 'https://s.example/a');
      await host.close(owner);
      calls.clear();
      await host.close(owner);
      expect(calls, isEmpty);
    },
  );

  test('events reach listeners only while someone owns the view', () async {
    final seen = <WebAppEvent>[];
    host.events.listen(seen.add);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> native(String name) => messenger.handlePlatformMessage(
      NativeWebAppHost.channelName,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('event', {'event': name}),
      ),
      (_) {},
    );
    await native('loaded');
    expect(seen, isEmpty);
    final owner = Object();
    await host.open(owner, 'https://s.example/a');
    await native('loaded');
    await native('crashed');
    await Future<void>.delayed(Duration.zero);
    expect(seen, [WebAppEvent.loaded, WebAppEvent.crashed]);
  });

  test('page messages and replies pass only for the owner', () async {
    final seen = <String>[];
    host.messages.listen(seen.add);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> native(Object? data) => messenger.handlePlatformMessage(
      NativeWebAppHost.channelName,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('event', {'event': 'message', 'data': data}),
      ),
      (_) {},
    );
    await native('before');
    final owner = Object();
    await host.open(owner, 'https://s.example/a');
    await native('hello');
    await native(7);
    await Future<void>.delayed(Duration.zero);
    expect(seen, ['hello']);
    calls.clear();
    await host.post(Object(), '{}');
    expect(calls, isEmpty);
    await host.post(owner, '{}');
    expect(calls, ['post']);
  });
}
