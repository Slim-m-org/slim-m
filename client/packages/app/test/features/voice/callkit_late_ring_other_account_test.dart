// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The iPhone's call screen rings before or after the account it is for has the
/// ring: either way that account ends up holding the system call.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../accounts/account_host_harness.dart';

const _channel = MethodChannel('top.npcserver.slimm/callkit_incoming');
const _ring = {
  'channel_id': 'dm-1',
  'ring_id': 'ring-1',
  'caller_id': 'caller-1',
  'remaining_ms': 20000,
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late AccountHarness h;
  late ProviderContainer first;
  late ProviderContainer second;
  late StreamController<api.ServerEvent> secondLive;
  late List<String> declined;
  late List<String> ended;

  Future<void> nativeSends(String event) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('onCallKitEvent', {'event': event, 'id': 'uuid-1'}),
      ),
      (_) {},
    );
    await pumpEventQueueTimes(40);
  }

  /// The ring reaches the second account, as a frame or from the read after a reconnect.
  Future<void> secondGetsTheRing({required bool live}) async {
    if (live) {
      secondLive.add(
        const api.CallRinging(
          channelId: 'dm-1',
          ringId: 'ring-1',
          callerId: 'caller-1',
        ),
      );
    } else {
      await second
          .read(dmCallRingControllerProvider.notifier)
          .restoreAfterLive();
    }
    await pumpEventQueueTimes(40);
    expect(
      second.read(dmCallRingControllerProvider).incoming?.ringId,
      'ring-1',
    );
  }

  Future<void> secondRingIsCanceled() async {
    secondLive.add(
      const api.CallRingEnded(
        channelId: 'dm-1',
        ringId: 'ring-1',
        outcome: api.CallOutcome.canceled,
      ),
    );
    await pumpEventQueueTimes(40);
  }

  setUp(() async {
    declined = [];
    ended = [];
    secondLive = StreamController<api.ServerEvent>.broadcast();
    addTearDown(secondLive.close);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      if (call.method == 'endCall') {
        ended.add((call.arguments as Map)['id'] as String);
      }
      return null;
    });
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        null,
      ),
    );
    h = AccountHarness(
      extraOverrides: [
        callKitIncomingChannelProvider.overrideWith(
          (ref) => CallKitIncomingChannel(enabled: true),
        ),
        liveEventsProvider.overrideWith(
          (ref) => ref.read(serverUrlProvider).host.startsWith('second')
              ? secondLive.stream
              : const Stream.empty(),
        ),
        apiProvider.overrideWith((ref) {
          final host = ref.read(serverUrlProvider).host;
          final client = testApi((request) async {
            if (request.url.path.endsWith('/voice/ring/decline')) {
              declined.add('$host ${request.url.pathSegments[1]}');
              return http.Response('', 204);
            }
            return http.Response(
              jsonEncode({
                'rings': [if (host.startsWith('second')) _ring],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }, session: ref.read(sessionProvider));
          ref.onDispose(client.close);
          return client;
        }),
      ],
    );
    addTearDown(h.dispose);
    await h.seed('https://first.example', user: 'u1', active: true);
    await h.seed('https://second.example', user: 'u2');
    await h.boot();
    await pumpEventQueueTimes(40);
    first = h.host.runtimeFor('https://first.example')!.container;
    second = h.host.runtimeFor('https://second.example')!.container;
    first.read(dmCallRingControllerProvider);
    second.read(dmCallRingControllerProvider);
    await pumpEventQueueTimes(40);
  });

  for (final live in [true, false]) {
    for (final inCall in [true, false]) {
      group('${live ? 'a live ring' : 'a ring read back'}, the first account '
          '${inCall ? 'in a call' : 'only on screen'}:', () {
        setUp(() async {
          if (inCall) {
            first.read(testCallProvider.notifier).state = connectedCall;
            await pumpEventQueueTimes();
          }
          await nativeSends('ringing');
          await secondGetsTheRing(live: live);
        });

        test('declining on the call screen declines it', () async {
          await nativeSends('ended');

          expect(declined, ['second.example dm-1']);
          expect(
            second.read(dmCallRingControllerProvider).callKit,
            CallKitPhase.none,
          );
          expect(
            first.read(dmCallRingControllerProvider).callKit,
            CallKitPhase.none,
          );
        });

        test('the caller hanging up ends the system call', () async {
          await secondRingIsCanceled();

          expect(ended, ['uuid-1']);
          expect(declined, isEmpty);
        });
      });
    }
  }

  group('the call screen rings after the second account has the ring, '
      'the first account in a call:', () {
    setUp(() async {
      first.read(testCallProvider.notifier).state = connectedCall;
      await pumpEventQueueTimes();
      await secondGetsTheRing(live: true);
      await nativeSends('ringing');
    });

    test('the caller hanging up ends the system call', () async {
      await secondRingIsCanceled();

      expect(ended, ['uuid-1']);
      expect(declined, isEmpty);
    });

    test('declining on the call screen declines it', () async {
      await nativeSends('ended');

      expect(declined, ['second.example dm-1']);
      expect(
        second.read(dmCallRingControllerProvider).callKit,
        CallKitPhase.none,
      );
    });

    test('the account in the call keeps nothing of it', () {
      expect(
        first.read(dmCallRingControllerProvider).callKit,
        CallKitPhase.none,
      );
      expect(
        second.read(dmCallRingControllerProvider).callKit,
        CallKitPhase.ringing,
      );
    });
  });
}
