// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A moderator's move takes the call screen along: whoever was looking at the
/// old channel's call looks at the new one, not at an offer to go back.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_move_follower.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/confirmed_join.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

GoRouter _router(String at) => GoRouter(
  initialLocation: '/channels/$at',
  routes: [
    GoRoute(
      path: '/channels/:id',
      builder: (_, state) {
        final id = state.pathParameters['id']!;
        return Scaffold(
          body: id == 'text-1'
              ? const Text('general')
              : VoiceScreen(key: ValueKey(id), channelId: id),
        );
      },
    ),
  ],
);

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  Future<GoRouter> moved(
    WidgetTester tester, {
    required String lookingAt,
  }) async {
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final router = _router(lookingAt);
    addTearDown(router.dispose);
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [
        liveEventsProvider.overrideWithValue(events.stream),
        routerProvider.overrideWithValue(router),
        voiceRosterProvider.overrideWith(
          (ref, channelId) => Stream.value(const []),
        ),
      ],
    );
    harness.container.read(voiceMoveFollowerProvider);
    await controller.join('voice-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.light, AppTokens.light),
          routerConfig: router,
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(switchCallTitle), findsNothing);

    events.add(
      const api.VoiceMoved(
        fromChannelId: 'voice-1',
        toChannelId: 'voice-2',
        toChannelName: 'Games',
        movedById: 'u',
        movedByName: 'Alice',
      ),
    );
    await tester.pump();
    session.emitState(VoiceSessionState.connected);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(
      harness.container.read(voiceControllerProvider).channelId,
      'voice-2',
    );
    return router;
  }

  String at(GoRouter router) =>
      router.routerDelegate.currentConfiguration.uri.toString();

  Future<void> hangUp(WidgetTester tester) async {
    await harness.container.read(voiceControllerProvider.notifier).leave();
    await tester.pumpWidget(const SizedBox());
    // Past the moved notice, which takes itself down after four seconds.
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('control: somebody reading a text channel stays there', (
    tester,
  ) async {
    final router = await moved(tester, lookingAt: 'text-1');
    final where = at(router);
    await hangUp(tester);
    expect(where, '/channels/text-1');
  });

  testWidgets('the call screen follows to the new channel', (tester) async {
    final router = await moved(tester, lookingAt: 'voice-1');
    final offersBack = find.text(switchCallTitle).evaluate().length;
    final where = at(router);
    await hangUp(tester);
    expect(offersBack, 0, reason: 'offers to leave the call for the old one');
    expect(where, '/channels/voice-2');
  });
}
