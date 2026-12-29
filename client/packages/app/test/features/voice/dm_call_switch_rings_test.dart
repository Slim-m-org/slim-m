// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Calling someone while in another call first asks whether to switch. Whoever
/// takes their time over that question still has the other person called.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/dm_call_start.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/confirmed_join.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

void main() {
  late VoiceHarness harness;
  late StreamController<api.ServerEvent> events;
  late int rings;

  /// Presses Call on a direct message, [busy] in another call or not.
  Future<void> call(WidgetTester tester, {required bool busy}) async {
    harness = VoiceHarness();
    events = StreamController<api.ServerEvent>.broadcast();
    rings = 0;
    final rest = voiceApi();
    // `POST /voice/ring` answers as `RingResponse` in http/voice/voice_ring.rs does.
    final client = MockClient((request) async {
      if (request.method == 'POST' &&
          request.url.path.endsWith('/voice/ring')) {
        rings++;
        return http.Response(
          '{"ring_id":"ring-$rings","timeout_ms":30000,"do_not_disturb":[]}',
          200,
        );
      }
      final copy = http.Request(request.method, request.url)
        ..body = request.body;
      return http.Response.fromStream(await rest.send(copy));
    });
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      client,
      extraOverrides: [
        liveEventsProvider.overrideWithValue(events.stream),
        voiceRosterProvider.overrideWith(
          (ref, channelId) => Stream.value(const []),
        ),
      ],
    );
    if (busy) {
      await controller.join('voice-1');
      session.emitState(VoiceSessionState.connected);
    }
    startDmCall(harness.container.read, 'dm-1');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: VoiceScreen(channelId: 'dm-1', isDm: true),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await events.close();
    harness.dispose();
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('control: a call from no other call rings at once', (
    tester,
  ) async {
    await call(tester, busy: false);
    final seen = rings;
    await close(tester);
    expect(seen, 1);
  });

  testWidgets('switching after the first ring ran out rings again', (
    tester,
  ) async {
    await call(tester, busy: true);
    expect(find.text(switchCallTitle), findsOneWidget);
    // The server ends a ring nobody answered after RING_TIMEOUT, 30 seconds.
    await tester.pump(const Duration(seconds: 31));
    events.add(
      const api.CallRingEnded(
        channelId: 'dm-1',
        ringId: 'ring-1',
        outcome: api.CallOutcome.timedOut,
      ),
    );
    await tester.pump();
    await tester.pump();
    final before = rings;
    await tester.tap(find.text(switchCallConfirm));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final after = rings - before;
    await close(tester);
    expect(after, 1, reason: 'the caller is in the call and nobody is rung');
  });
}
