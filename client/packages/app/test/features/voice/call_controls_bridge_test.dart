// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The lock screen follows the call, its buttons reach the call, and a phone
/// call that ends gives a voice channel its audio back.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_controls_bridge.dart';
import 'package:slimm_platform/platform.dart';

const _channelName = 'top.npcserver.slimm/call_lifecycle';

Future<void> _fromNative(String method, Object? arguments) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _channelName,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );

class _Call {
  String? channelId = 'channel-1';
  bool connected = true;
  bool mic = true;
  bool speaker = true;
  bool system = false;
  final actions = <String>[];
  int titlesStopped = 0;

  CallControlsHost host() => CallControlsHost(
    channelId: () => channelId,
    connected: () => connected,
    connectedAt: () => DateTime.fromMillisecondsSinceEpoch(5000),
    microphoneEnabled: () => mic,
    speakerOn: () => speaker,
    isSystemCall: (_) => system,
    watchTitle: (_, onTitle) {
      onTitle('General');
      return () => titlesStopped++;
    },
    toggleMicrophone: () async {
      actions.add('mute');
      mic = !mic;
    },
    setSpeaker: (on) async {
      actions.add('speaker $on');
      speaker = on;
    },
    leave: () async {
      actions.add('leave');
      channelId = null;
    },
    resumeAudio: () async => actions.add('resume'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> sent;
  late CallLifecycleChannel lifecycle;
  late _Call call;
  late CallControlsBridge bridge;

  setUp(() async {
    sent = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(_channelName), (c) async {
          sent.add(c);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(_channelName), null),
    );
    lifecycle = CallLifecycleChannel(isIOS: false, isAndroid: true);
    addTearDown(lifecycle.dispose);
    await lifecycle.callStarted(callId: 'channel-1', displayName: 'Voice call');
    sent.clear();
    call = _Call();
    bridge = CallControlsBridge(lifecycle, call.host());
    addTearDown(bridge.dispose);
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test(
    'a connected call is drawn with its name, clock and mute state',
    () async {
      bridge.refresh();
      await settle();

      expect(sent.single.method, 'callPresentation');
      expect(
        sent.single.arguments,
        allOf(
          containsPair('title', 'General'),
          containsPair('startedAtMs', 5000),
          containsPair('muted', false),
          containsPair('speakerOn', true),
        ),
      );
    },
  );

  test('a call that is not up takes the controls down', () async {
    bridge.refresh();
    await settle();
    sent.clear();

    call.connected = false;
    bridge.refresh();
    await settle();

    expect(sent.single.method, 'callPresentationEnded');
  });

  test('muting from the lock screen mutes the call and redraws it', () async {
    bridge.refresh();
    await settle();
    sent.clear();

    await _fromNative('callControl', {'action': 'toggleMute'});
    await settle();

    expect(call.actions, ['mute']);
    expect(sent.single.arguments, containsPair('muted', true));
  });

  test('the speaker button flips the loudspeaker', () async {
    await _fromNative('callControl', {'action': 'toggleSpeaker'});
    await settle();

    expect(call.actions, ['speaker false']);
  });

  test('hang up leaves the call', () async {
    await _fromNative('callControl', {'action': 'leave'});
    await settle();

    expect(call.actions, ['leave']);
  });

  test('a button with no call behind it does nothing', () async {
    call.channelId = null;

    await _fromNative('callControl', {'action': 'leave'});
    await settle();

    expect(call.actions, isEmpty);
  });

  test('a voice channel gets its audio back when a phone call ends', () async {
    await _fromNative('callEvent', {
      'kind': 'interruption',
      'type': 0,
      'options': 1,
    });
    await settle();

    expect(call.actions, ['resume']);
  });

  test('a DM call is left to CallKit when a phone call ends', () async {
    call.system = true;

    await _fromNative('callEvent', {
      'kind': 'interruption',
      'type': 0,
      'options': 1,
    });
    await settle();

    expect(call.actions, isEmpty);
  });

  test('an interruption outside a live call resumes nothing', () async {
    call.connected = false;

    await _fromNative('callEvent', {'kind': 'interruption', 'type': 0});
    await settle();

    expect(call.actions, isEmpty);
  });

  test('the name is no longer watched once the bridge goes', () async {
    bridge.refresh();
    await settle();

    bridge.dispose();

    expect(call.titlesStopped, 1);
  });
}
