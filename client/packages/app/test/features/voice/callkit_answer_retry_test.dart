// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call answered on the iPhone's call screen is not left up silent when the
/// first look for its ring fails: the next live socket looks again, and an
/// answer nothing ever joins is ended once the ring could no longer be there.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/fake_voice.dart';

const _channelName = 'top.npcserver.slimm/callkit_incoming';

const _tokens = api.TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

class _Rig {
  final ended = <String>[];

  /// What the server lists as ringing; null is a server that cannot be reached.
  List<Map<String, Object>>? outstanding;
  late final ProviderContainer container;
  late final FakeVoiceController voice;

  Future<void> nativeSends(String event) {
    return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _channelName,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('onCallKitEvent', {'event': event, 'id': 'uuid-1'}),
          ),
          (_) {},
        );
  }
}

_Rig _rig() {
  final rig = _Rig();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(_channelName), (
        call,
      ) async {
        if (call.method == 'endCall') {
          rig.ended.add((call.arguments as Map)['id'] as String);
        }
        return call.method == 'takePending' ? <Object>[] : null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(_channelName), null),
  );
  rig.container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      routerProvider.overrideWithValue(
        GoRouter(
          routes: [GoRoute(path: '/', builder: (_, __) => throw 0)],
        ),
      ),
      callKitIncomingChannelProvider.overrideWithValue(
        CallKitIncomingChannel(enabled: true),
      ),
      voiceControllerProvider.overrideWith(
        (ref) => rig.voice = FakeVoiceController(ref, recording: true),
      ),
      storeProvider.overrideWith((ref) async => throw StateError('no store')),
      apiProvider.overrideWith((ref) {
        final client = testApi((request) async {
          final rings = rig.outstanding;
          if (request.url.path != '/voice/rings/incoming' || rings == null) {
            return http.Response('', 500);
          }
          return http.Response(
            jsonEncode({'rings': rings}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }, session: api.SessionStore(tokens: _tokens));
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  addTearDown(rig.container.dispose);
  rig.container.read(dmCallRingControllerProvider);
  rig.container.read(voiceControllerProvider);
  return rig;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a lookup that failed is made again when the socket is live', () async {
    final rig = _rig();
    await rig.nativeSends('ringing');
    await rig.nativeSends('answered');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(rig.voice.joins, isEmpty);

    rig.outstanding = [
      {
        'channel_id': 'dm-1',
        'ring_id': 'ring-1',
        'caller_id': 'caller-1',
        'remaining_ms': 20000,
      },
    ];
    await rig.container
        .read(dmCallRingControllerProvider.notifier)
        .restoreAfterLive();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(rig.voice.joins, ['dm-1']);
    expect(rig.ended, isEmpty);
  });

  testWidgets('an answer nothing ever joins is ended after the ring window', (
    tester,
  ) async {
    final rig = _rig();
    await rig.nativeSends('ringing');
    await rig.nativeSends('answered');
    await tester.pump(const Duration(seconds: 29));
    expect(rig.ended, isEmpty);

    await tester.pump(const Duration(seconds: 2));

    expect(rig.ended, ['uuid-1']);
    expect(
      rig.container.read(dmCallRingControllerProvider).callKit,
      CallKitPhase.none,
    );
  });
}
