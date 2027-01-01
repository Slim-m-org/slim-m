// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A resize or somebody speaking must keep the call stage it already has:
/// a new element would drop its state and remount the video under it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_in_call.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/call_stage_layout.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

VoiceParticipant _bob({required bool speaking}) => VoiceParticipant(
  identity: 'user-bob',
  name: 'Bob',
  isLocal: false,
  isSpeaking: speaking,
  isMuted: false,
  isScreenSharing: false,
  audioLevel: speaking ? 0.6 : 0,
);

const _me = VoiceParticipant(
  identity: 'user-1',
  name: 'Me',
  isLocal: true,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: false,
);

Element _only<T extends Widget>(WidgetTester tester) =>
    tester.allElements.singleWhere((e) => e.widget is T);

/// Outlasts the pane's tween and the stage's fade.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
}

void main() {
  testWidgets('the call stage is the same one across widths and speaking', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final harness = VoiceHarness();
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) =>
              const Stream<List<api.VoiceRosterParticipant>>.empty(),
        ),
        membersProvider.overrideWith((ref) async => const []),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
      ],
    );
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: VoiceScreen(channelId: 'channel-1')),
        ),
      ),
    );
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pump();
    session.emitParticipants([_me, _bob(speaking: false)]);
    await _settle(tester);

    final inCall = _only<VoiceInCall>(tester);
    final layout = _only<CallStageLayout>(tester);
    void expectSameStage(String after) {
      expect(_only<VoiceInCall>(tester), same(inCall), reason: after);
      expect(_only<CallStageLayout>(tester), same(layout), reason: after);
    }

    for (final width in [1000.0, 700.0, 390.0, 1400.0]) {
      tester.view.physicalSize = Size(width, 900);
      await _settle(tester);
      expectSameStage('width $width');
    }

    session.emitParticipants([_me, _bob(speaking: true)]);
    await _settle(tester);
    expectSameStage('somebody speaking');

    await controller.leave();
  });
}
