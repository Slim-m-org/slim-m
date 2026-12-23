// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Declining on the iPhone's call screen reaches the account holding the ring,
/// even while another account is in a call and takes every system event. A ring
/// that only timed out there declines nobody's.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../accounts/account_host_harness.dart';

const _channelName = 'top.npcserver.slimm/callkit_incoming';

Future<void> _nativeSends(
  String event, {
  String id = 'uuid-1',
  bool ringId = false,
}) {
  return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        _channelName,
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (mode, how) in [
    for (final m in ['held there', 'known to the server only', 'one account'])
      for (final h in ['android', 'ios', 'ios timeout']) (m, h),
  ]) {
    final holds = mode == 'held there';
    final single = mode == 'one account';
    final timedOut = how == 'ios timeout';
    test(
      timedOut
          ? 'a system ring that timed out declines nothing: $mode'
          : 'a decline of a ring is not lost: $mode, $how',
      () async {
        final declined = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(_channelName),
              (_) async => null,
            );
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel(_channelName),
                null,
              ),
        );
        final h = AccountHarness(
          extraOverrides: [
            routerProvider.overrideWithValue(
              GoRouter(
                routes: [GoRoute(path: '/', builder: (_, __) => throw 0)],
              ),
            ),
            callKitIncomingChannelProvider.overrideWith(
              (ref) => CallKitIncomingChannel(enabled: true),
            ),
            apiProvider.overrideWith((ref) {
              final host = ref.read(serverUrlProvider).host;
              final client = testApi((request) async {
                if (request.url.path.endsWith('/voice/ring/decline')) {
                  declined.add('$host ${request.url.pathSegments[1]}');
                  return http.Response('', 204);
                }
                final rings = host.startsWith(single ? 'first' : 'second')
                    ? [
                        {
                          'channel_id': 'dm-1',
                          'ring_id': 'ring-1',
                          'caller_id': 'caller-1',
                          'remaining_ms': 20000,
                        },
                      ]
                    : <Map<String, Object>>[];
                return http.Response(
                  jsonEncode({'rings': rings}),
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
        if (!single) await h.seed('https://second.example', user: 'u2');
        h.host.createFirst();
        await h.host.start();
        await pumpEventQueueTimes(40);
        final first = h.host.runtimeFor('https://first.example')!.container;
        final second = single
            ? first
            : h.host.runtimeFor('https://second.example')!.container;
        second.read(dmCallRingControllerProvider);
        if (holds) {
          await second
              .read(dmCallRingControllerProvider.notifier)
              .restoreAfterLive();
          expect(
            second.read(dmCallRingControllerProvider).incoming?.ringId,
            'ring-1',
          );
        }
        if (!single) {
          first.read(testCallProvider.notifier).state = connectedCall;
        }
        first.read(dmCallRingControllerProvider);
        await pumpEventQueueTimes(40);

        if (how == 'android') {
          await _nativeSends('declined', id: 'ring-1', ringId: true);
        } else {
          await _nativeSends('ringing');
          await _nativeSends(timedOut ? 'unanswered' : 'ended');
        }
        await pumpEventQueueTimes(40);

        expect(declined, [
          if (!timedOut) single ? 'first.example dm-1' : 'second.example dm-1',
        ]);
      },
    );
  }
}
