// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app waking when the server is away, slow to catch up or woken for again and again.
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/sync/providers/sync_settling.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../support/wake_up_phone.dart';
import '../support/wake_up_server.dart';

/// Somebody only the member list of a channel opened after waking names.
const _ada = {
  'id': 'u-ada',
  'username': 'ada',
  'display_name': 'Ada',
  'created_at': 0,
};

void main() {
  for (final (name, fault) in <(String, http.Response Function())>[
    ('unreachable', () => throw http.ClientException('no route')),
    ('restarting behind its proxy', () => http.Response('', 502)),
  ]) {
    testWidgets('waking while the server is $name for ten seconds', (
      tester,
    ) async {
      final server = WakeUpServer(voiceChannels: 12);
      final phone = await launchWakeUpPhone(tester, server);
      await phone.pass(const Duration(seconds: 5));
      phone.sleep();
      server.sockets.last.ends();
      await phone.pass(const Duration(seconds: 60));
      server.lapse(phone.container.read(sessionProvider));
      server.inCall['voice-0'] = ['u-ada'];
      server.served.clear();
      server.intercept = (_) => fault();
      phone.wake();
      await phone.pass(const Duration(seconds: 10));
      server.intercept = null;
      await phone.untilLive();
      await phone.pass(const Duration(seconds: 3));
      expect(phone.container.read(sessionProvider).isSignedIn, isTrue);
      expect(server.withStatus(429), 0);
      expect(phone.container.read(syncSettlingProvider), isFalse);
      expect(phone.inCall('voice-0'), ['u-ada']);
      await phone.close();
    });
  }

  testWidgets('a long catch-up after waking does not keep presence waiting', (
    tester,
  ) async {
    final server = WakeUpServer(voiceChannels: 3);
    var catchUp = Duration.zero;
    server.intercept = (request) async {
      if (request.url.path == '/sync') await Future<void>.delayed(catchUp);
      return request.url.queryParameters['channel'] == 'voice-1'
          ? http.Response(jsonEncode([_ada]), 200)
          : null;
    };
    final phone = await launchWakeUpPhone(tester, server);
    await phone.pass(const Duration(seconds: 5));
    phone.sleep();
    server.sockets.last.ends();
    await phone.pass(const Duration(seconds: 60));
    server.lapse(phone.container.read(sessionProvider));
    server.served.clear();
    catchUp = const Duration(seconds: 6);
    final woke = clock.now();
    phone.wake();
    await phone.pass(const Duration(milliseconds: 500));
    phone.container.listen(presenceSeedProvider('voice-1'), (_, _) {});
    await phone.pass(const Duration(seconds: 20));
    final asked = [
      for (final s in server.served)
        if (s.path == '/presence') s.at.difference(woke),
    ];
    await phone.close();
    expect(asked.first, lessThan(const Duration(seconds: 4)));
  });

  testWidgets('awake again and again in a short while', (tester) async {
    final server = WakeUpServer(voiceChannels: 12);
    final phone = await launchWakeUpPhone(tester, server);
    await phone.pass(const Duration(seconds: 10));
    server.served.clear();
    for (var i = 0; i < 6; i++) {
      phone.sleep();
      await phone.pass(const Duration(milliseconds: 300));
      phone.wake();
      await phone.pass(const Duration(milliseconds: 100));
    }
    server.inCall['voice-0'] = ['u-ada'];
    phone.sleep();
    await phone.pass(const Duration(seconds: 1));
    phone.wake();
    await phone.pass(const Duration(seconds: 5));
    expect(phone.inCall('voice-0'), ['u-ada']);
    expect(phone.container.read(syncSettlingProvider), isFalse);
    await phone.close();
  });
}
