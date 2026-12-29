// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A [DmCallRingController] wired to a mocked CallKit channel, a fake call and a fake server.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_alert_policy.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'fake_voice.dart';

const callKitChannelName = 'top.npcserver.slimm/callkit_incoming';

const callKitTokens = api.TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

const ringFrame = api.CallRinging(
  channelId: 'dm-1',
  ringId: 'ring-1',
  callerId: 'caller-1',
);

Map<String, Object> outstandingRing(String channelId, String ringId) => {
  'channel_id': channelId,
  'ring_id': ringId,
  'caller_id': 'caller-1',
  'remaining_ms': 20000,
};

class CallKitRig {
  CallKitRig(
    this.container,
    this.events,
    this.voice,
    this.router,
    this.ended,
    this.declined,
  );

  final ProviderContainer container;
  final StreamController<api.ServerEvent> events;
  final FakeVoiceController voice;
  final GoRouter router;

  /// Call ids Dart asked the native side to end.
  final List<String> ended;

  /// Channels whose ring the server was asked to decline.
  final List<String> declined;

  DmCallRingState get ring => container.read(dmCallRingControllerProvider);

  Future<void> nativeSends(
    String event, {
    String id = 'uuid-1',
    bool ringId = false,
  }) {
    return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          callKitChannelName,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('onCallKitEvent', {
              'event': event,
              'id': id,
              if (ringId) 'ring_id': true,
            }),
          ),
          (_) {},
        );
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 20));
}

/// [outstanding] is what the server lists as still ringing; null is a server
/// that cannot be reached.
Future<CallKitRig> callKitRig({
  List<Map<String, String>> pending = const [],
  List<Map<String, Object>>? outstanding,
  Completer<bool>? firstAsk,
  Completer<void>? loading,
}) async {
  final ended = <String>[];
  final declined = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(callKitChannelName), (
        call,
      ) async {
        if (call.method == 'endCall') {
          ended.add((call.arguments as Map)['id'] as String);
        }
        return call.method == 'takePending' ? pending : null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(callKitChannelName),
          null,
        ),
  );
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final router = GoRouter(
    routes: [GoRoute(path: '/', builder: (_, __) => throw 0)],
  );
  late FakeVoiceController voice;
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(tokens: callKitTokens),
      ),
      liveEventsProvider.overrideWithValue(events.stream),
      routerProvider.overrideWithValue(router),
      callKitIncomingChannelProvider.overrideWithValue(
        CallKitIncomingChannel(enabled: true),
      ),
      voiceControllerProvider.overrideWith(
        (ref) => voice = FakeVoiceController(ref, recording: true),
      ),
      if (firstAsk != null)
        messageAlertPolicyProvider.overrideWithValue(SlowPolicy(firstAsk)),
      if (loading != null)
        dmCallRingControllerProvider.overrideWith(
          (ref) => SlowLoad(ref, loading),
        ),
      storeProvider.overrideWith((ref) async => throw StateError('no store')),
      apiProvider.overrideWith((ref) {
        final client = testApi((request) async {
          if (request.url.path.endsWith('/voice/ring/decline')) {
            declined.add(request.url.pathSegments[1]);
            return http.Response('', 204);
          }
          if (request.url.path != '/voice/rings/incoming' ||
              outstanding == null) {
            return http.Response('', 500);
          }
          return http.Response(
            jsonEncode({'rings': outstanding}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }, session: api.SessionStore(tokens: callKitTokens));
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  addTearDown(container.dispose);
  container.read(dmCallRingControllerProvider);
  container.read(voiceControllerProvider);
  final rig = CallKitRig(container, events, voice, router, ended, declined);
  await rig.settle();
  return rig;
}

/// Whether the first ring rings is only known once [first] completes.
class SlowPolicy extends Fake implements MessageAlertPolicy {
  SlowPolicy(this.first);

  final Completer<bool> first;
  var _asked = false;

  @override
  Future<bool> callRings(String channelId) {
    if (_asked) return Future.value(true);
    _asked = true;
    return first.future;
  }
}

class SlowLoad extends DmCallRingController {
  SlowLoad(super.ref, this.loading);

  final Completer<void> loading;

  @override
  Future<void> ensureChannelLoaded(String channelId) => loading.future;
}
