// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// CallKit events held by the native side are taken once, and later ones
/// arrive live.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart';

const _channelName = 'top.npcserver.slimm/callkit_incoming';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('pending events come back in order and bad rows are dropped', () async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(_channelName),
      (call) async => [
        {'event': 'ringing', 'id': 'a'},
        {'event': 'nonsense', 'id': 'a'},
        {'event': 'answered', 'id': 'a'},
        {'event': 'unanswered', 'id': 'b'},
      ],
    );
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(_channelName),
        null,
      ),
    );
    final channel = CallKitIncomingChannel(enabled: true);
    addTearDown(channel.dispose);

    final pending = await channel.takePending();
    expect(pending.map((e) => e.kind), [
      CallKitIncomingKind.ringing,
      CallKitIncomingKind.answered,
      CallKitIncomingKind.unanswered,
    ]);
  });

  test('a live event reaches the stream', () async {
    final channel = CallKitIncomingChannel(enabled: true);
    addTearDown(channel.dispose);
    final seen = <CallKitIncomingKind>[];
    channel.events.listen((e) => seen.add(e.kind));

    await binding.defaultBinaryMessenger.handlePlatformMessage(
      _channelName,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onCallKitEvent', {'event': 'ended', 'id': 'a'}),
      ),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(seen, [CallKitIncomingKind.ended]);
  });

  test('off iOS nothing is pending', () async {
    expect(await CallKitIncomingChannel(enabled: false).takePending(), isEmpty);
  });

  test('endCall names the system call to end', () async {
    final seen = <MethodCall>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(_channelName),
      (call) async {
        seen.add(call);
        return null;
      },
    );
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(_channelName),
        null,
      ),
    );
    final channel = CallKitIncomingChannel(enabled: true);
    addTearDown(channel.dispose);

    await channel.endCall('uuid-1');

    expect(seen.single.method, 'endCall');
    expect(seen.single.arguments, {'id': 'uuid-1'});
  });

  test('a decline from the Android notification is a known event', () async {
    final channel = CallKitIncomingChannel(enabled: true);
    addTearDown(channel.dispose);
    final seen = <CallKitIncomingEvent>[];
    channel.events.listen(seen.add);

    await binding.defaultBinaryMessenger.handlePlatformMessage(
      _channelName,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onCallKitEvent', {'event': 'declined', 'id': 'r'}),
      ),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);

    expect(seen.single.kind, CallKitIncomingKind.declined);
    expect(seen.single.callId, 'r');
  });
}
