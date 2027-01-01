// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Rejoin call" in a DM after a declined or unanswered ring calls the other
/// person again, unless they are already in the room.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

Future<int> _rejoinAndCountRings(
  WidgetTester tester, {
  required List<api.VoiceRosterParticipant> roster,
}) async {
  final harness = VoiceHarness();
  var rings = 0;
  void onRequest(http.Request r) {
    if (r.method == 'POST' && r.url.path.endsWith('/voice/ring')) rings++;
  }

  try {
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(onRequest: onRequest),
      extraOverrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) => Stream.value(roster),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: VoiceScreen(channelId: 'channel-1', isDm: true),
          ),
        ),
      ),
    );
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pump();
    await controller.leave();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Rejoin call'), findsOneWidget);
    expect(rings, 0, reason: 'nothing rings before the button is pressed');

    await tester.tap(find.text('Rejoin call'));
    await tester.pump();
    await tester.pump();
    return rings;
  } finally {
    harness.dispose();
  }
}

void main() {
  testWidgets('rejoining an empty DM call rings the other person again', (
    tester,
  ) async {
    final rings = await _rejoinAndCountRings(tester, roster: const []);
    expect(rings, 1);
  });

  testWidgets('rejoining a DM call the other person is in does not ring', (
    tester,
  ) async {
    final rings = await _rejoinAndCountRings(
      tester,
      roster: const [
        api.VoiceRosterParticipant(userId: 'user-2', displayName: 'Bob'),
      ],
    );
    expect(rings, 0);
  });

  testWidgets('a call that ended unheard says so once and is called again', (
    tester,
  ) async {
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final asked = <Uri>[];
    final rest = voiceApi();
    final client = MockClient((request) async {
      asked.add(request.url);
      if (request.url.queryParameters['automatic'] == 'true') {
        return http.Response(
          '{"error":"this call has ended","code":"call_ended"}',
          409,
          headers: {'content-type': 'application/json'},
        );
      }
      final copy = http.Request(request.method, request.url);
      return http.Response.fromStream(await rest.send(copy));
    });
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      client,
      extraOverrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) => Stream.value(const []),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: VoiceScreen(channelId: 'channel-1', isDm: true),
          ),
        ),
      ),
    );
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pump();
    session.dropWith(VoiceDisconnect.connectionLost);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('This call has ended.'), findsOneWidget);
    expect(find.text('No answer.'), findsNothing);
    final refusals = asked.where((u) => u.query.contains('automatic')).length;
    await tester.pump(const Duration(minutes: 1));
    expect(refusals, 1);
    expect(asked.where((u) => u.query.contains('automatic')), hasLength(1));

    asked.clear();
    await tester.tap(find.text('Call again'));
    await tester.pump();
    await tester.pump();
    final paths = asked.map((u) => u.path);
    expect(paths.where((p) => p.endsWith('/voice/ring')), hasLength(1));
    expect(paths.where((p) => p.endsWith('/voice/token')), hasLength(1));
  });
}
