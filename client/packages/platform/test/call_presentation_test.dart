// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which calls are system calls, what the lock screen is told about the rest,
/// and the buttons it sends back.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart';

const _channelName = 'top.npcserver.slimm/call_lifecycle';

final _presentation = CallPresentation(
  title: 'General',
  startedAt: DateTime.fromMillisecondsSinceEpoch(1000),
  muted: false,
  speakerOn: true,
  canSpeaker: true,
  canLeave: true,
);

void _mockPlugin(Future<Object?> Function(MethodCall call)? handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(_channelName), handler);
}

Future<void> _fromNative(String method, Object? arguments) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      _channelName,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      ),
      (_) {},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('which calls are system calls', () {
    test('only a DM call is', () {
      expect(isSystemCall(direct: true), isTrue);
      expect(isSystemCall(direct: false), isFalse);
    });

    test('iOS lets CallKit show a DM call and draws everything else itself',
        () {
      expect(presentsCallControls(isIOS: true, direct: true), isFalse);
      expect(presentsCallControls(isIOS: true, direct: false), isTrue);
    });

    test('Android draws its own controls for every call', () {
      expect(presentsCallControls(isIOS: false, direct: true), isTrue);
      expect(presentsCallControls(isIOS: false, direct: false), isTrue);
    });
  });

  group('CallControl.fromWire', () {
    test('reads every button and ignores one it does not know', () {
      for (final control in CallControl.values) {
        expect(CallControl.fromWire(control.name), control);
      }
      expect(CallControl.fromWire('deafen'), isNull);
      expect(CallControl.fromWire(null), isNull);
    });
  });

  group('CallLifecycleChannel.present', () {
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      _mockPlugin((call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => _mockPlugin(null));
    });

    test('a voice channel on iOS is drawn, and a repeat is not sent again',
        () async {
      final lifecycle = CallLifecycleChannel(isIOS: true);
      addTearDown(lifecycle.dispose);
      await lifecycle.callStarted(callId: 'c', displayName: 'Voice call');
      calls.clear();

      await lifecycle.present(_presentation);
      await lifecycle.present(_presentation);

      expect(calls.map((c) => c.method), ['callPresentation']);
      expect(calls.single.arguments, containsPair('title', 'General'));
      expect(calls.single.arguments, containsPair('startedAtMs', 1000));
      expect(calls.single.arguments, containsPair('muted', false));
    });

    test('a DM call on iOS keeps the CallKit screen and sends nothing',
        () async {
      final lifecycle = CallLifecycleChannel(isIOS: true);
      addTearDown(lifecycle.dispose);
      await lifecycle.callStarted(
          callId: 'c', displayName: 'Voice call', direct: true);
      calls.clear();

      await lifecycle.present(_presentation);

      expect(calls, isEmpty);
    });

    test('a DM call on Android is drawn too', () async {
      final lifecycle = CallLifecycleChannel(isIOS: false, isAndroid: true);
      addTearDown(lifecycle.dispose);
      await lifecycle.callStarted(
          callId: 'c', displayName: 'Voice call', direct: true);
      calls.clear();

      await lifecycle.present(_presentation);

      expect(calls.map((c) => c.method), ['callPresentation']);
    });

    test('nothing is drawn before a call was reported or on desktop', () async {
      final phone = CallLifecycleChannel(isIOS: true);
      final desktop = CallLifecycleChannel(isIOS: false, isAndroid: false);
      addTearDown(phone.dispose);
      addTearDown(desktop.dispose);

      await phone.present(_presentation);
      await desktop.present(_presentation);

      expect(calls, isEmpty);
    });

    test('null takes it down once', () async {
      final lifecycle = CallLifecycleChannel(isIOS: true);
      addTearDown(lifecycle.dispose);
      await lifecycle.callStarted(callId: 'c', displayName: 'Voice call');
      await lifecycle.present(_presentation);
      calls.clear();

      await lifecycle.present(null);
      await lifecycle.present(null);

      expect(calls.map((c) => c.method), ['callPresentationEnded']);
    });

    test('a changed mute state is sent', () async {
      final lifecycle = CallLifecycleChannel(isIOS: true);
      addTearDown(lifecycle.dispose);
      await lifecycle.callStarted(callId: 'c', displayName: 'Voice call');
      await lifecycle.present(_presentation);
      calls.clear();

      await lifecycle.present(CallPresentation(
        title: _presentation.title,
        startedAt: _presentation.startedAt,
        muted: true,
        speakerOn: true,
        canSpeaker: true,
        canLeave: true,
      ));

      expect(calls.single.arguments, containsPair('muted', true));
    });
  });

  group('CallLifecycleChannel from the native side', () {
    test('a pressed button surfaces as a control', () async {
      final lifecycle = CallLifecycleChannel(isIOS: false, isAndroid: true);
      addTearDown(lifecycle.dispose);
      final heard = <CallControl>[];
      final sub = lifecycle.controls.listen(heard.add);
      addTearDown(sub.cancel);

      await _fromNative('callControl', {'action': 'toggleMute'});
      await _fromNative('callControl', {'action': 'leave'});
      await _fromNative('callControl', {'action': 'unknown'});

      expect(heard, [CallControl.toggleMute, CallControl.leave]);
    });

    test('an interruption that ended says whether to resume', () async {
      final lifecycle = CallLifecycleChannel(isIOS: true);
      addTearDown(lifecycle.dispose);
      final heard = <bool>[];
      final sub = lifecycle.interruptionEnds.listen(heard.add);
      addTearDown(sub.cancel);

      await _fromNative('callEvent', {'kind': 'interruption', 'type': 1});
      await _fromNative(
          'callEvent', {'kind': 'interruption', 'type': 0, 'options': 1});
      await _fromNative('callEvent', {'kind': 'interruption', 'type': 0});
      await _fromNative('callEvent', {'kind': 'routeChange'});

      expect(heard, [true, false]);
    });

    test('a channel call is not muted through CallKit', () async {
      final calls = <MethodCall>[];
      _mockPlugin((call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => _mockPlugin(null));
      final lifecycle = CallLifecycleChannel(isIOS: true);
      addTearDown(lifecycle.dispose);

      await lifecycle.callStarted(callId: 'c', displayName: 'Voice call');
      calls.clear();
      await lifecycle.callMuted(muted: true);

      expect(calls, isEmpty);
    });
  });
}
