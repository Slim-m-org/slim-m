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
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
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

final _play = find.byTooltip('Play or pause');
final _card = find.byKey(FullscreenVideoDock.dockKey);

Future<TestGesture> _moveMouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  addTearDown(mouse.removePointer);
  await mouse.addPointer(location: const Offset(600, 300));
  await mouse.moveTo(const Offset(610, 300));
  await _settle(tester);
  return mouse;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('the player is the top row of the dock, under its handle', (
    tester,
  ) async {
    await _open(tester, bots: true);
    await _settle(tester);
    expect(_play.hitTestable(), findsOneWidget);
    final card = tester.getRect(_card);
    final play = tester.getRect(_play);
    final handle = tester.getRect(find.byTooltip('Hide controls'));
    expect(card.contains(play.topLeft), isTrue);
    expect(card.contains(play.bottomRight), isTrue);
    expect(
      handle.bottom,
      closeTo(card.top, 1),
      reason: 'handle joins the card',
    );
    expect(
      tester.getRect(find.byIcon(AppIcons.leaveCall)).top,
      greaterThan(play.bottom),
      reason: 'the call row sits under the player in the same card',
    );
    expect(card.bottom, lessThanOrEqualTo(_window.height));
  });

  testWidgets(
    'the handle folds it away, and moving the mouse leaves it folded',
    (tester) async {
      await _open(tester, bots: true);
      final mouse = await _moveMouse(tester);
      expect(_play.hitTestable(), findsOneWidget);
      await mouse.moveTo(tester.getCenter(find.byTooltip('Hide controls')));
      await _settle(tester);
      await mouse.down(tester.getCenter(find.byTooltip('Hide controls')));
      await mouse.up();
      await _settle(tester);
      expect(_play.hitTestable(), findsNothing);
      await mouse.moveTo(const Offset(500, 200));
      await _settle(tester);
      expect(find.text("Jellyfin's screen"), findsOneWidget);
      expect(_play.hitTestable(), findsNothing, reason: 'still folded');

      await tester.tap(find.byTooltip('Show controls'));
      await _settle(tester);
      expect(_play.hitTestable(), findsOneWidget);
    },
  );

  testWidgets('it hides with the other controls and comes back', (
    tester,
  ) async {
    await _open(tester, bots: true);
    await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
    await _settle(tester);
    expect(_play.hitTestable(), findsNothing);
    expect(find.text("Jellyfin's screen"), findsNothing);
    await _moveMouse(tester);
    expect(_play.hitTestable(), findsOneWidget);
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
