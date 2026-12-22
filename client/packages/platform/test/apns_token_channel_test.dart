// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tests for the APNs token bridge: the hex-format contract, platform gating,
/// and every ordering the native side can arrive in.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart';

const _channelName = 'top.npcserver.slimm/push';

void _mock(Future<Object?> Function(MethodCall call)? handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(_channelName), handler);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('hexEncodeToken', () {
    test('lowercase, zero-padded, and unseparated', () {
      // 0x0f and 0x00 catch the padding bug: a naive toRadixString without
      // padLeft would emit "f" and "" instead of "0f" and "00".
      expect(hexEncodeToken([0x00, 0x0f, 0xff, 0xa1]), '000fffa1');
    });

    test('an empty token is an empty string, not an error', () {
      expect(hexEncodeToken(const []), '');
    });
  });

  group('ApnsTokenChannel.fetch', () {
    test('not iOS is ApnsUnsupported, without touching the channel', () async {
      var touched = false;
      _mock((call) async {
        touched = true;
        return null;
      });
      addTearDown(() => _mock(null));

      final result = await ApnsTokenChannel(isIOS: false).fetch();

      expect(result, isA<ApnsUnsupported>());
      expect(touched, isFalse);
    });

    test('asks native for notification permission before reading a token',
        () async {
      final calls = <String>[];
      _mock((call) async {
        calls.add(call.method);
        return call.method == 'getToken' ? 'abcd1234' : null;
      });
      addTearDown(() => _mock(null));

      await ApnsTokenChannel(isIOS: true).fetch();

      expect(calls.first, 'requestAuthorization');
      expect(calls, contains('getToken'));
    });

    test('a build without the permission call still reads its token', () async {
      _mock((call) async {
        if (call.method == 'requestAuthorization') {
          throw MissingPluginException();
        }
        return call.method == 'getToken' ? 'abcd1234' : null;
      });
      addTearDown(() => _mock(null));

      final result = await ApnsTokenChannel(isIOS: true).fetch();

      expect(result, isA<ApnsTokenReady>());
    });

    test('a cached token is ApnsTokenReady', () async {
      _mock((call) async => switch (call.method) {
            'getToken' => 'abcd1234',
            _ => null,
          });
      addTearDown(() => _mock(null));

      final result = await ApnsTokenChannel(isIOS: true).fetch();

      expect(result, isA<ApnsTokenReady>());
      expect((result as ApnsTokenReady).token, 'abcd1234');
    });

    test(
        'a cached registration error is ApnsRegistrationFailed with the '
        'reason preserved', () async {
      _mock((call) async => switch (call.method) {
            'getRegistrationError' => 'no push entitlement',
            _ => null,
          });
      addTearDown(() => _mock(null));

      final result = await ApnsTokenChannel(isIOS: true)
          .fetch(timeout: const Duration(seconds: 30));

      expect(result, isA<ApnsRegistrationFailed>());
      expect(
        (result as ApnsRegistrationFailed).reason,
        'no push entitlement',
      );
    });

    test('nothing arriving within the timeout is ApnsTokenPending', () async {
      _mock((call) async => null);
      addTearDown(() => _mock(null));

      final result = await ApnsTokenChannel(isIOS: true)
          .fetch(timeout: const Duration(milliseconds: 20));

      expect(result, isA<ApnsTokenPending>());
    });

    test('no plugin registered at all is ApnsTokenPending, not a hang',
        () async {
      // Deliberately no handler: nothing answers the channel, the way a
      // desktop build with the wrong isIOS override would behave.
      _mock(null);
      final result = await ApnsTokenChannel(isIOS: true).fetch();

      expect(result, isA<ApnsTokenPending>());
    });

    test('a token arriving mid-probe is not dropped', () async {
      // The native side can deliver in the gap between the getToken and
      // getRegistrationError round trips. See ApnsTokenChannel.fetch.
      late Future<void> deliver;
      _mock((call) async {
        switch (call.method) {
          case 'getToken':
            return null;
          case 'getRegistrationError':
            // Simulate the token landing while this reply is in flight.
            deliver = TestDefaultBinaryMessengerBinding
                .instance.defaultBinaryMessenger
                .handlePlatformMessage(
              _channelName,
              const StandardMethodCodec().encodeMethodCall(
                const MethodCall('onToken', 'abc123'),
              ),
              (_) {},
            );
            return null;
        }
        return null;
      });
      addTearDown(() => _mock(null));

      final channel = ApnsTokenChannel(isIOS: true);
      final result = await channel.fetch(
        timeout: const Duration(milliseconds: 300),
      );
      await deliver;
      expect(result, isA<ApnsTokenReady>());
      expect((result as ApnsTokenReady).token, 'abc123');
    });
  });

  group('ApnsTokenChannel live registration error', () {
    test('an error delivered while waiting is a failure with its reason',
        () async {
      _mock((call) async => null);
      addTearDown(() => _mock(null));

      final channel = ApnsTokenChannel(isIOS: true);
      final result = channel.fetch(timeout: const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        _channelName,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onRegistrationError', 'denied'),
        ),
        (_) {},
      );

      final outcome = await result;
      expect(outcome, isA<ApnsRegistrationFailed>());
      expect((outcome as ApnsRegistrationFailed).reason, 'denied');
    });
  });

  group('ApnsTokenChannel VoIP token', () {
    test('not iOS has none and never touches the channel', () async {
      var touched = false;
      _mock((call) async {
        touched = true;
        return 'voip';
      });
      addTearDown(() => _mock(null));

      expect(await ApnsTokenChannel(isIOS: false).cachedVoipToken(), isNull);
      expect(touched, isFalse);
    });

    test('the cached token is returned as native holds it', () async {
      _mock((call) async => call.method == 'getVoipToken' ? 'ab12' : null);
      addTearDown(() => _mock(null));

      expect(await ApnsTokenChannel(isIOS: true).cachedVoipToken(), 'ab12');
    });

    test('no plugin registered is null, not a throw', () async {
      _mock(null);
      expect(await ApnsTokenChannel(isIOS: true).cachedVoipToken(), isNull);
    });

    test('a token pushed from native reaches onVoipToken', () async {
      _mock((call) async => null);
      addTearDown(() => _mock(null));
      final channel = ApnsTokenChannel(isIOS: true);
      final next = channel.onVoipToken.first;

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        _channelName,
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('onVoipToken', 'cafe')),
        (_) {},
      );

      expect(await next, 'cafe');
    });
  });

  group('ApnsTokenChannel.resetRegistration', () {
    test('asks native to drop the token, then fetch waits for the new one',
        () async {
      var token = 'old0';
      final calls = <String>[];
      _mock((call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'resetRegistration':
            token = '';
            return null;
          case 'getToken':
            return token.isEmpty ? null : token;
        }
        return null;
      });
      addTearDown(() => _mock(null));
      final channel = ApnsTokenChannel(isIOS: true);

      expect(await channel.resetRegistration(), isTrue);
      final fetched = channel.fetch(timeout: const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        _channelName,
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('onToken', 'new1')),
        (_) {},
      );

      final result = await fetched;
      expect(calls.first, 'resetRegistration');
      expect((result as ApnsTokenReady).token, 'new1');
    });

    test('off iOS there is nothing to reset', () async {
      expect(await ApnsTokenChannel(isIOS: false).resetRegistration(), isFalse);
    });

    test('a build without the call reports false instead of throwing',
        () async {
      _mock((call) async => throw MissingPluginException());
      addTearDown(() => _mock(null));
      expect(await ApnsTokenChannel(isIOS: true).resetRegistration(), isFalse);
    });
  });

  group('ApnsTokenChannel native helpers', () {
    test('notificationsAllowed is false only for a denied status', () async {
      var status = 'denied';
      _mock((call) async => status);
      addTearDown(() => _mock(null));
      final channel = ApnsTokenChannel(isIOS: true);

      expect(await channel.notificationsAllowed(), isFalse);
      status = 'notDetermined';
      expect(await channel.notificationsAllowed(), isTrue);
      expect(
          await ApnsTokenChannel(isIOS: false).notificationsAllowed(), isNull);
    });

    test('whileKeptAlive brackets the work and ends the task on failure',
        () async {
      final calls = <String>[];
      _mock((call) async {
        calls.add(call.method);
        return call.method == 'beginBackgroundTask' ? 3 : null;
      });
      addTearDown(() => _mock(null));
      final channel = ApnsTokenChannel(isIOS: true);

      await expectLater(
        channel.whileKeptAlive<void>(() async => throw StateError('x')),
        throwsStateError,
      );

      expect(calls, ['beginBackgroundTask', 'endBackgroundTask']);
    });

    test('a task iOS expired tells its holder once, an ended one never',
        () async {
      var id = 0;
      _mock((call) async => call.method == 'beginBackgroundTask' ? ++id : null);
      addTearDown(() => _mock(null));
      final channel = ApnsTokenChannel(isIOS: true);
      final expired = <String>[];
      await channel.beginBackgroundTask(onExpired: () => expired.add('first'));
      final second = await channel.beginBackgroundTask(
          onExpired: () => expired.add('second'));
      await channel.endBackgroundTask(second!);

      await channel.debugExpireBackgroundTask(1);
      await channel.debugExpireBackgroundTask(1);
      await channel.debugExpireBackgroundTask(second);

      expect(expired, ['first']);
    });

    test('onToken announces a token arriving with no fetch pending', () async {
      final channel = ApnsTokenChannel(isIOS: true);
      final next = channel.onToken.first;

      await channel.debugDeliverToken('aa');

      expect(await next, 'aa');
    });
  });
}
