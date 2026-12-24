// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sharer is told over the call stage that their shared screen is paused.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/share_paused_notice.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_strip_indicator.dart';
import 'package:slimm_app/src/features/channels/widgets/rail_call_summary.dart';
import 'package:slimm_app/src/widgets/status_pill.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

const _me = VoiceParticipant(
  identity: 'me',
  name: 'me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: true,
);

void main() {
  testWidgets('the rail row says paused in short, and in full to a reader', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: RailCallSummary(
            channelName: 'lounge',
            connectedAt: null,
            screenSharing: true,
            sharePaused: true,
            onOpen: () async {},
          ),
        ),
      ),
    );

    expect(find.text(sharePausedLabel), findsOneWidget);
    expect(find.byTooltip(sharePausedMessage), findsOneWidget);
    final node = find.bySemanticsLabel(RegExp(sharePausedMessage));
    expect(tester.getSemantics(node), isSemantics(isLiveRegion: false));
    semantics.dispose();
  });

  testWidgets('a paused share is said once and clears on resume', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    final harness = VoiceHarness();
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) =>
              const Stream<List<VoiceRosterParticipant>>.empty(),
        ),
      ],
    );
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: Column(
              children: [
                Expanded(child: VoiceScreen(channelId: 'channel-1')),
                VoiceStripIndicator(),
              ],
            ),
          ),
        ),
      ),
    );
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pump();
    session.emitParticipants([_me]);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(sharePausedMessage), findsNothing);

    session.sharePauses.add(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(sharePausedMessage), findsOneWidget);
    expect(
      tester.getSemantics(find.text(sharePausedMessage)),
      isSemantics(isLiveRegion: true),
    );
    expect(find.textContaining('share paused'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byKey(StatusPill.surfaceKey),
        matching: find.text('Stop sharing'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(session.shareCalls.last.enabled, isFalse);
    expect(find.text(sharePausedMessage), findsNothing);
    expect(find.textContaining('share paused'), findsNothing);
    await controller.share.setScreenShare(true);
    await tester.pump(const Duration(seconds: 1));

    session.sharePauses.add(false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(sharePausedMessage), findsNothing);

    semantics.dispose();
    await harness.container.read(voiceControllerProvider.notifier).leave();
  });
}
