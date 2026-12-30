// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Accept on a private call while in another call switches at once, as the
/// phone's own call screen does; it does not ask a second time.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/confirmed_join.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

GoRouter _router() => GoRouter(
  initialLocation: '/channels/voice-1',
  routes: [
    GoRoute(
      path: '/channels/:id',
      builder: (_, state) {
        final id = state.pathParameters['id']!;
        return Scaffold(
          body: VoiceScreen(
            key: ValueKey(id),
            channelId: id,
            isDm: id == 'dm-1',
          ),
        );
      },
    ),
  ],
);

/// The direct message is already stored; a real drift read never completes under a widget test's clock.
class _Ring extends DmCallRingController {
  _Ring(super.ref);

  @override
  Future<void> ensureChannelLoaded(String channelId) async {}
}

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  testWidgets('accept from another call joins without asking', (tester) async {
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final router = _router();
    addTearDown(router.dispose);
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [
        liveEventsProvider.overrideWithValue(events.stream),
        routerProvider.overrideWithValue(router),
        dmCallRingControllerProvider.overrideWith(_Ring.new),
        voiceRosterProvider.overrideWith(
          (ref, channelId) => Stream.value(const []),
        ),
      ],
    );
    final ring = harness.container.read(dmCallRingControllerProvider.notifier);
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

    unawaited(
      ring.accept(
        const IncomingDmCallRing(
          channelId: 'dm-1',
          ringId: 'ring-1',
          callerId: 'alice',
        ),
      ),
    );
    var asked = 0;
    Future<void> watch() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        asked += find.text(switchCallTitle).evaluate().length;
      }
    }

    await watch();
    session.emitState(VoiceSessionState.connected);
    await watch();
    final shown = router.routerDelegate.currentConfiguration.uri.path;
    final joined = harness.container.read(voiceControllerProvider).channelId;

    await controller.leave();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    expect(shown, '/channels/dm-1');
    expect(joined, 'dm-1');
    expect(asked, 0, reason: 'asks again after Accept');
  });
}
