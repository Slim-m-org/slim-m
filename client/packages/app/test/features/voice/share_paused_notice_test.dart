// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sharer is told over the call stage that their shared screen is paused.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

import '../../ui_snapshot_support.dart' show loadRealFonts;
import 'voice_controller_harness.dart';

const _me = VoiceParticipant(
  identity: 'me',
  name: 'me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: true,
);

late VoiceHarness _harness;

/// The call screen and the phone's strip, joined and sharing.
Future<FakeSession> _sharing(
  WidgetTester tester, {
  Size size = const Size(1200, 900),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final harness = _harness = VoiceHarness();
  final session = FakeSession();
  final controller = harness.controllerWith(
    session,
    voiceApi(),
    extraOverrides: [
      voiceRosterProvider.overrideWith(
        (ref, channelId) => const Stream<List<VoiceRosterParticipant>>.empty(),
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
  await controller.share.setScreenShare(true);
  await tester.pump(const Duration(seconds: 1));
  return session;
}

/// Inside the test body, so the call's timers are gone when they are checked.
Future<void> _leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _harness.container.read(voiceControllerProvider.notifier).leave();
}

/// The notice and the strip swap in over two frames.
Future<void> _say(
  WidgetTester tester,
  FakeSession session,
  SharePauseState state,
) async {
  session.sharePauses.add(state);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  // The widths under test are words; the test font makes every letter a square.
  setUpAll(loadRealFonts);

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
            stall: pausedStall,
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
    final semantics = tester.ensureSemantics();
    final session = await _sharing(tester);
    expect(find.text(sharePausedMessage), findsNothing);

    await _say(tester, session, SharePauseState.paused);
    expect(find.text(sharePausedMessage), findsOneWidget);
    expect(
      tester.getSemantics(find.text(sharePausedMessage)),
      isSemantics(isLiveRegion: true),
    );
    expect(find.text(sharePausedLabel), findsWidgets);
    expect(find.textContaining('You are sharing'), findsNothing);

    await _say(tester, session, SharePauseState.none);
    expect(find.text(sharePausedMessage), findsNothing);
    expect(find.text(sharePausedLabel), findsNothing);
    await _leave(tester);
    semantics.dispose();
  });

  testWidgets('the notice can stop the share', (tester) async {
    final session = await _sharing(tester);
    await _say(tester, session, SharePauseState.paused);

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
    expect(find.text(sharePausedLabel), findsNothing);
    await _leave(tester);
  });

  testWidgets('the rail row says that nothing is shared yet, with no timer', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: RailCallSummary(
            channelName: 'lounge',
            connectedAt: DateTime.now(),
            screenSharing: true,
            stall: nothingSharedStall,
            onOpen: () async {},
          ),
        ),
      ),
    );

    expect(find.text(nothingSharedLabel), findsOneWidget);
    expect(find.byTooltip(nothingSharedMessage), findsOneWidget);
    expect(find.text(' - sharing'), findsNothing);
    expect(find.textContaining(':'), findsNothing);
  });

  testWidgets('a screen that gives no picture yet asks for no choice', (
    tester,
  ) async {
    final session = await _sharing(tester);

    await _say(tester, session, SharePauseState.noPicture);
    expect(find.text(noPictureMessage), findsOneWidget);
    expect(find.text(nothingSharedMessage), findsNothing);
    expect(find.text(noPictureLabel), findsWidgets);
    await _leave(tester);
  });

  testWidgets('a share that came to nothing is said calmly, then goes', (
    tester,
  ) async {
    final session = await _sharing(tester);

    session.sourceLost.add(false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Nothing was shared.'), findsOneWidget);

    await tester.pump(BannerSeverity.info.autoDismiss!);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Nothing was shared.'), findsNothing);
    expect(
      _harness.container.read(voiceControllerProvider).nothingWasShared,
      isFalse,
    );
    await _leave(tester);
  });

  testWidgets('a phone at twice the text size reads all of nothing shared', (
    tester,
  ) async {
    final session = await _sharing(
      tester,
      size: const Size(390, 844),
      textScale: 2,
    );
    await _say(tester, session, SharePauseState.nothingChosen);

    final strip = find.descendant(
      of: find.byKey(voiceStripKey),
      matching: find.text(nothingSharedLabel),
    );
    final words = tester.renderObject<RenderParagraph>(strip);
    expect(words.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });

  testWidgets('an open chooser is said before anything is shared', (
    tester,
  ) async {
    final session = await _sharing(tester);
    await _harness.container
        .read(voiceControllerProvider.notifier)
        .share
        .setScreenShare(false);
    session.shareCalls.clear();

    await _say(tester, session, SharePauseState.nothingChosen);
    expect(find.text(nothingSharedMessage), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byKey(StatusPill.surfaceKey),
        matching: find.text('Stop sharing'),
      ),
    );
    await tester.pump();
    expect(session.shareCalls.single.enabled, isFalse);
    await _leave(tester);
  });

  testWidgets('a share that never had a picture is said so', (tester) async {
    final session = await _sharing(tester);

    await _say(tester, session, SharePauseState.nothingChosen);
    expect(find.text(nothingSharedMessage), findsOneWidget);
    expect(find.text(sharePausedMessage), findsNothing);
    expect(find.textContaining('You are sharing'), findsNothing);
    final strip = find.byKey(voiceStripKey);
    expect(
      find.descendant(of: strip, matching: find.text(nothingSharedLabel)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: strip, matching: find.textContaining(':')),
      findsNothing,
    );
    await _leave(tester);
  });

  testWidgets('a phone at twice the text size still reads share paused', (
    tester,
  ) async {
    final session = await _sharing(
      tester,
      size: const Size(390, 844),
      textScale: 2,
    );
    await _say(tester, session, SharePauseState.paused);

    final strip = find.descendant(
      of: find.byKey(voiceStripKey),
      matching: find.text(sharePausedLabel),
    );
    expect(
      tester.renderObject<RenderParagraph>(strip).didExceedMaxLines,
      isFalse,
    );
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });
}
