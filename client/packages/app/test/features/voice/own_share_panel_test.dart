// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The panel that stands in for the preview of our own share: what it says,
/// what it offers, and what the stage and the menus leave out beside it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_pane.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/own_share_preview.dart';
import 'package:slimm_app/src/features/voice/providers/popout_window.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_app/src/features/voice/widgets/share_stage_grid.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/menu_gestures.dart';
import '../canvas/canvas_pane_harness.dart';
import 'voice_controller_harness.dart';

const _me = VoiceParticipant(
  identity: 'me',
  name: 'Ana',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: true,
);

/// What the rule would say, with a press on "Show preview" still counting.
final _rule = StateProvider<OwnSharePreview>((_) => OwnSharePreview.mirrors);

List<Override> _overrides(OwnSharePreview rule, {SharePauseState? pause}) => [
  _rule.overrideWith((_) => rule),
  ownSharePreviewProvider.overrideWith((ref) {
    final said = ref.watch(_rule);
    return said == OwnSharePreview.mayMirror &&
            ref.watch(ownShareAnywayProvider)
        ? OwnSharePreview.anyway
        : said;
  }),
  popOutSupportedProvider.overrideWithValue(true),
  voiceControllerProvider.overrideWith(
    (ref) => FixedVoiceController(
      ref,
      VoiceState(
        channelId: 'c1',
        state: VoiceSessionState.connected,
        screenSharing: true,
        sharePause: pause ?? SharePauseState.none,
        participants: const [_me],
      ),
    ),
  ),
];

Future<({ProviderContainer container, List<String> calls})> _pump(
  WidgetTester tester,
  OwnSharePreview rule, {
  Widget? page,
  SharePauseState? pause,
  VoidCallback? onFocus,
  Size size = const Size(800, 450),
}) async {
  final calls = <String>[];
  final container = ProviderContainer(
    overrides: _overrides(rule, pause: pause),
  );
  addTearDown(container.dispose);
  tester.view.physicalSize = const Size(900, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: size.width,
              height: size.height,
              child:
                  page ??
                  Builder(
                    builder: (context) => shareStageTile(
                      context,
                      _me,
                      container.read(voiceControllerProvider.notifier),
                      onStopSharing: () => calls.add('stop'),
                      onFocus: onFocus,
                    ),
                  ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
  return (container: container, calls: calls);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final picture = find.byKey(const Key('fake-share-view-me'));
  final stage = find.byKey(const Key('share-stage-me'));

  testWidgets('says we share and why there is no preview, with Stop sharing', (
    tester,
  ) async {
    final rig = await _pump(tester, OwnSharePreview.mirrors);
    expect(find.text("You're sharing this screen"), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        "You're sharing this screen. "
        'A preview would show inside itself.',
      ),
      findsOneWidget,
    );
    expect(find.text('Show preview'), findsNothing);
    expect(
      find.text('You are sharing your screen'),
      findsNothing,
      reason: 'the panel says it already',
    );
    await tester.tap(find.text('Stop sharing'));
    expect(rig.calls, ['stop']);
  });

  testWidgets('a share with no picture says that instead', (tester) async {
    await _pump(tester, OwnSharePreview.mirrors, pause: SharePauseState.paused);
    expect(find.text('Share paused'), findsOneWidget);
    expect(find.text("You're sharing this screen"), findsNothing);
  });

  testWidgets('a phone keeps Show preview clear of Stop sharing', (
    tester,
  ) async {
    await _pump(tester, OwnSharePreview.mayMirror, size: const Size(358, 201));
    final show = tester.getRect(find.widgetWithText(AppButton, 'Show preview'));
    final stop = tester.getRect(find.text('Stop sharing'));
    expect(show.bottom, lessThan(stop.top - 8));
  });

  testWidgets('full screen and pop out are not offered beside it', (
    tester,
  ) async {
    await _pump(tester, OwnSharePreview.mirrors, onFocus: () {});
    await rightClickMenu(tester, stage);
    expect(find.text("Focus Ana's screen"), findsOneWidget);
    expect(find.text('Full screen'), findsNothing);
    expect(find.text('Pop out stream'), findsNothing);
    expect(find.byTooltip('Full screen'), findsNothing);
  });

  testWidgets('a double click opens no full screen page', (tester) async {
    await _pump(tester, OwnSharePreview.mirrors);
    await tester.tap(stage, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(stage, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.bySemanticsLabel('Exit full screen'), findsNothing);
  });

  testWidgets('one press shows the preview, and the menu puts it away', (
    tester,
  ) async {
    await _pump(tester, OwnSharePreview.mayMirror);
    expect(picture, findsNothing);
    await tester.tap(find.text('Show preview'));
    await tester.pump();
    expect(picture, findsOneWidget);
    expect(find.text('You are sharing your screen'), findsOneWidget);

    await rightClickMenu(tester, stage);
    expect(find.text('Full screen'), findsOneWidget);
    expect(find.text('Pop out stream'), findsNothing);
    await tester.tap(find.text('Hide preview'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(picture, findsNothing);
    expect(find.text('Show preview'), findsOneWidget);
  });

  testWidgets('the keyboard reaches Show preview', (tester) async {
    await _pump(tester, OwnSharePreview.mayMirror);
    bool onButton() =>
        Focus.of(tester.element(find.text('Show preview'))).hasPrimaryFocus;
    for (var i = 0; i < 6 && !onButton(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(onButton(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(picture, findsOneWidget);
  });

  testWidgets('moving onto the shared screen takes a drawn preview away', (
    tester,
  ) async {
    final rig = await _pump(tester, OwnSharePreview.clear);
    expect(picture, findsOneWidget);
    rig.container.read(_rule.notifier).state = OwnSharePreview.mirrors;
    await tester.pump();
    expect(picture, findsNothing);
  });

  testWidgets('full screen offers the preview too', (tester) async {
    await _pump(
      tester,
      OwnSharePreview.mayMirror,
      page: const FullscreenVideoView(
        identity: 'me',
        label: 'Your screen',
        kind: FullscreenVideoKind.screenShare,
      ),
    );
    expect(picture, findsNothing);
    await tester.tap(find.text('Show preview'));
    await tester.pump();
    expect(picture, findsOneWidget);

    await tester.tap(find.widgetWithText(AppButton, 'Hide preview'));
    await tester.pump();
    expect(picture, findsNothing);
    expect(find.text('Hide preview'), findsNothing);
    expect(find.text('Show preview'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('full screen has nothing to hide where the preview is safe', (
    tester,
  ) async {
    await _pump(
      tester,
      OwnSharePreview.clear,
      page: const FullscreenVideoView(
        identity: 'me',
        label: 'Your screen',
        kind: FullscreenVideoKind.screenShare,
      ),
    );
    expect(picture, findsOneWidget);
    expect(find.text('Hide preview'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Escape still leaves full screen after Hide preview', (
    tester,
  ) async {
    await _pump(
      tester,
      OwnSharePreview.mayMirror,
      page: Builder(
        builder: (context) => TextButton(
          onPressed: () => showFullscreenVideo(
            context,
            identity: 'me',
            label: 'Your screen',
            kind: FullscreenVideoKind.screenShare,
          ),
          child: const Text('Open'),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Show preview'));
    await tester.pump();
    bool onHide() =>
        Focus.of(tester.element(find.text('Hide preview'))).hasPrimaryFocus;
    for (var i = 0; i < 8 && !onHide(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(onHide(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(picture, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.bySemanticsLabel('Exit full screen'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a pop-out never draws our screen, and offers nothing', (
    tester,
  ) async {
    await _pump(
      tester,
      OwnSharePreview.clear,
      page: const PopOutWindowView(
        feed: (identity: 'me', name: 'Ana', kind: FeedKind.screenShare),
      ),
    );
    expect(picture, findsNothing);
    // Nobody knows which monitor the pop-out stands on.
    expect(find.text("You're sharing a screen"), findsOneWidget);
    expect(find.text('The preview may show inside itself.'), findsOneWidget);
    expect(find.text('Show preview'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the canvas tile carries the panel and its button', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = CanvasPaneFixture();
    final container = fixture.container(
      extraOverrides: [
        channelJoinMutedProvider.overrideWithValue((_) async => false),
        ..._overrides(OwnSharePreview.mayMirror),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    container.read(canvasOpenProvider.notifier).state = 'c1';
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(body: CanvasPane(channelId: 'c1')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(picture, findsNothing);
    expect(find.text("You're sharing a screen"), findsOneWidget);
    await tester.tap(find.text('Show preview'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(picture, findsOneWidget);
    expect(find.text("You're sharing a screen"), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
