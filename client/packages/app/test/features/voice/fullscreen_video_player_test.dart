// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A movie bot's stream shown full screen keeps the dock's player controls, and
/// they come and go with the rest of the full screen controls.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_controls_reveal.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

const _bot = api.ChannelBotUi(
  botUserId: 'jelly',
  botUsername: 'jellyfin',
  botDisplayName: 'Jellyfin',
  messageMenu: [],
  callControls: [
    api.BotUiEntry(id: 'pause', label: 'Play or pause', icon: 'pause'),
    api.BotUiEntry(id: 'stop', label: 'Stop', icon: 'stop'),
  ],
);

const _window = Size(1200, 800);

Future<void> _open(
  WidgetTester tester, {
  required bool bots,
  String watching = 'jelly',
}) async {
  tester.view.physicalSize = _window;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  const jelly = VoiceParticipant(
    identity: 'jelly',
    name: 'Jellyfin',
    isSpeaking: false,
    isMuted: false,
    isLocal: false,
    isScreenSharing: true,
  );
  const ada = VoiceParticipant(
    identity: 'ada',
    name: 'Ada',
    isSpeaking: false,
    isMuted: false,
    isLocal: false,
    isScreenSharing: true,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        voiceControllerProvider.overrideWith(
          (ref) => FakeVoiceController(
            ref,
            recording: true,
            session: FakeSession(),
            initial: const VoiceState(
              channelId: 'c-main',
              state: VoiceSessionState.connected,
              participants: [jelly, ada],
            ),
          ),
        ),
        channelBotUiProvider(
          'c-main',
        ).overrideWith((ref) async => bots ? [_bot] : const []),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showFullscreenVideo(
              context,
              identity: watching,
              label: "Jellyfin's screen",
              kind: FullscreenVideoKind.screenShare,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void main() {
  testWidgets('the player controls sit on screen, clear of the dock handle', (
    tester,
  ) async {
    await _open(tester, bots: true);
    final play = find.byTooltip('Play or pause');
    expect(play, findsOneWidget);
    final rect = tester.getRect(play);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(_window.width));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(_window.height));
    final handle = tester.getRect(find.byTooltip('Show controls'));
    expect(rect.bottom, lessThanOrEqualTo(handle.top));
  });

  testWidgets('they hide with the other controls and come back', (
    tester,
  ) async {
    await _open(tester, bots: true);
    await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
    await tester.pump();
    expect(find.byTooltip('Play or pause'), findsNothing);
    expect(find.text("Jellyfin's screen"), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 300));
    await mouse.moveTo(const Offset(610, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byTooltip('Play or pause'), findsOneWidget);
  });

  testWidgets('another person\'s share gets no player from a bot on the call', (
    tester,
  ) async {
    await _open(tester, bots: true, watching: 'ada');
    expect(find.byTooltip('Show controls'), findsOneWidget);
    expect(find.byTooltip('Play or pause'), findsNothing);
  });

  testWidgets('no bot on the call, no player', (tester) async {
    await _open(tester, bots: false);
    expect(find.byTooltip('Play or pause'), findsNothing);
  });
}
