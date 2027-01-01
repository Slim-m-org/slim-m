// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A single tap toggles the chrome instantly, a fast double tap enters full
/// screen only where that gesture is turned on, and an idle, playing video
/// hides its own chrome and brings it back on tap. Under a pointer the chrome
/// follows hover and window focus, and carries a volume slider.
///
/// One real `Player` for the whole file, created in [setUpAll] and disposed
/// in [tearDownAll], rather than one per test: media_kit's native player is
/// expensive to spin up and tear down, and each test only needs it to hold
/// still while the widget above it changes, not a fresh instance of its own.
/// Ordered so the one test that starts real playback runs last, since
/// nothing after it depends on the player still being paused.
library;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_app/src/features/voice/widgets/video_controls_bar.dart';
import 'package:slimm_app/src/features/voice/widgets/video_playback_controls.dart';
import 'package:slimm_design_system/design_system.dart';

Widget _harness({
  required Player player,
  bool touchGestures = true,
  VoidCallback? onToggleFullscreen,
  VoidCallback? onSave,
  Duration autoHideDelay = kVideoControlsAutoHide,
  double height = 180,
  double width = 320,
}) {
  return ProviderScope(
    child: AppTouchTargets(
      enabled: touchGestures,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SizedBox(
            width: width,
            height: height,
            child: VideoPlaybackControls(
              player: player,
              isFullscreen: false,
              onToggleFullscreen: onToggleFullscreen ?? () {},
              onSave: onSave,
              autoHideDelay: autoHideDelay,
              child: const ColoredBox(color: Colors.black),
            ),
          ),
        ),
      ),
    ),
  );
}

Finder get _bar => find.byType(AnimatedOpacity);

double _barOpacity(WidgetTester tester) =>
    tester.widget<AnimatedOpacity>(_bar).opacity;

/// A tap near the top of the frame, clear of the touch-sized control bar
/// pinned to the bottom - the bar alone can run taller than this harness's
/// whole frame, so a tap at the frame's center can land on the bar itself
/// rather than the plain video area behind it.
Future<void> _tapVideoArea(WidgetTester tester) {
  final topLeft = tester.getTopLeft(find.byType(VideoPlaybackControls));
  return tester.tapAt(topLeft + const Offset(20, 12));
}

/// A player that only counts play toggles, so no libmpv is involved.
class _TogglePlayer implements Player {
  int toggles = 0;

  @override
  PlayerState get state => const PlayerState();

  @override
  late final PlayerStream stream = _EmptyStream();

  @override
  Future<void> playOrPause({bool notify = true}) async => toggles += 1;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _EmptyStream implements PlayerStream {
  @override
  Stream<bool> get playing => const Stream.empty();

  @override
  Stream<Duration> get position => const Stream.empty();

  @override
  Stream<Duration> get duration => const Stream.empty();

  @override
  Stream<double> get volume => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  late Player player;

  setUpAll(() {
    MediaKit.ensureInitialized();
    player = Player();
  });

  tearDownAll(() => player.dispose());

  testWidgets('a hidden bar is out of the focus order and Tab reveals it', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(player: player, touchGestures: false));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_barOpacity(tester), 0);
    final excluded = find.ancestor(
      of: find.byWidgetPredicate((w) => w is VideoControlsBar),
      matching: find.byWidgetPredicate((w) => w is ExcludeFocus),
    );
    expect(tester.widget<ExcludeFocus>(excluded.first).excluding, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 300));

    expect(_barOpacity(tester), 1);
    expect(tester.widget<ExcludeFocus>(excluded.first).excluding, isFalse);
  });

  testWidgets('the forced dark theme is the same one across rebuilds', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(player: player));
    ThemeData bar() => Theme.of(tester.element(_bar));
    final before = bar();

    await _tapVideoArea(tester);
    await tester.pump(kDoubleTapTimeout ~/ 4);

    expect(identical(bar(), before), isTrue);
  });

  testWidgets(
    'a single tap toggles the bar immediately, well under the double tap '
    'timeout',
    (tester) async {
      await tester.pumpWidget(_harness(player: player));
      expect(_barOpacity(tester), 1);

      await _tapVideoArea(tester);
      await tester.pump(kDoubleTapTimeout ~/ 4);
      expect(_barOpacity(tester), 0);

      // Past the double tap window, so this is its own single tap.
      await tester.pump(kDoubleTapTimeout);
      await _tapVideoArea(tester);
      await tester.pump(kDoubleTapTimeout ~/ 4);
      expect(_barOpacity(tester), 1);
    },
  );

  testWidgets('a fast double tap enters full screen when touch is on', (
    tester,
  ) async {
    var toggled = 0;
    await tester.pumpWidget(
      _harness(player: player, onToggleFullscreen: () => toggled++),
    );

    await _tapVideoArea(tester);
    await tester.pump(const Duration(milliseconds: 50));
    await _tapVideoArea(tester);
    await tester.pump(const Duration(milliseconds: 50));

    expect(toggled, 1);
  });

  testWidgets(
    'a fast double tap does nothing on a wide window with no touch gestures',
    (tester) async {
      var toggled = 0;
      await tester.pumpWidget(
        _harness(
          player: player,
          touchGestures: false,
          onToggleFullscreen: () => toggled++,
        ),
      );

      await _tapVideoArea(tester);
      await tester.pump(const Duration(milliseconds: 50));
      await _tapVideoArea(tester);
      await tester.pump(const Duration(milliseconds: 50));

      expect(toggled, 0);
    },
  );

  testWidgets('controls stay up while paused, however long it sits idle', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(player: player, autoHideDelay: const Duration(milliseconds: 20)),
    );

    await tester.pump(const Duration(seconds: 5));
    expect(_barOpacity(tester), 1);
  });

  testWidgets(
    'under a pointer the bar starts hidden behind a play button, shows on '
    'hover and hides when the pointer leaves',
    (tester) async {
      await tester.pumpWidget(_harness(player: player, touchGestures: false));
      expect(_barOpacity(tester), 0);
      expect(find.bySemanticsLabel('Play'), findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      // The harness pins the 320x180 frame to the top-left corner.
      await mouse.moveTo(const Offset(160, 60));
      await tester.pump();
      expect(_barOpacity(tester), 1);

      await mouse.moveTo(const Offset(700, 500));
      await tester.pump();
      expect(_barOpacity(tester), 0);
    },
  );

  testWidgets('the first click on the centre play button plays the video', (
    tester,
  ) async {
    final fake = _TogglePlayer();
    await tester.pumpWidget(
      _harness(player: fake, touchGestures: false, height: 400),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    // Hovering reveals the bar, which used to remove the button being aimed at.
    await mouse.moveTo(const Offset(160, 200));
    await tester.pump();

    await mouse.down(const Offset(160, 200));
    await mouse.up();
    await tester.pump();

    expect(fake.toggles, 1);
  });

  testWidgets(
    'a mouse click on the centre play button plays in a narrow window',
    (tester) async {
      tester.view.physicalSize = const Size(500, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fake = _TogglePlayer();
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(
              body: SizedBox(
                width: 480,
                height: 270,
                child: VideoPlaybackControls(
                  player: fake,
                  isFullscreen: false,
                  onToggleFullscreen: () {},
                  child: const ColoredBox(color: Colors.black),
                ),
              ),
            ),
          ),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(700, 500));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(const Offset(240, 135));
      await tester.pump();
      await mouse.moveTo(const Offset(700, 500));
      await tester.pump();
      final centre = tester.getCenter(find.bySemanticsLabel('Play').first);

      await mouse.moveTo(centre);
      await tester.pump();
      await mouse.down(centre);
      await mouse.up();
      await tester.pump();

      expect(fake.toggles, 1);
    },
  );

  testWidgets('the bar hides when the window loses focus', (tester) async {
    await tester.pumpWidget(_harness(player: player));
    expect(_barOpacity(tester), 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(_barOpacity(tester), 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('a pointer gets a volume slider, touch keeps only mute', (
    tester,
  ) async {
    // The pointer bar starts faded out, so this reads widgets, not semantics.
    final volume = find.byWidgetPredicate(
      (w) => w is AppSlider && w.semanticLabel == 'Volume',
    );
    await tester.pumpWidget(_harness(player: player, touchGestures: false));
    expect(volume, findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_harness(player: player));
    expect(volume, findsNothing);
    expect(find.bySemanticsLabel('Mute'), findsOneWidget);
  });

  testWidgets('save sits inside the bar only when the surface can save', (
    tester,
  ) async {
    var saved = 0;
    await tester.pumpWidget(_harness(player: player));
    expect(find.bySemanticsLabel('Save video'), findsNothing);

    await tester.pumpWidget(
      _harness(player: player, onSave: () => saved++, width: 420),
    );
    await tester.tap(find.bySemanticsLabel('Save video'));
    expect(saved, 1);
  });

  testWidgets('an idle playing video hides its bar and a tap brings it back', (
    tester,
  ) async {
    await tester.runAsync(() => player.play());

    await tester.pumpWidget(
      _harness(player: player, autoHideDelay: const Duration(milliseconds: 30)),
    );
    expect(_barOpacity(tester), 1);

    await tester.pump(const Duration(milliseconds: 100));
    expect(_barOpacity(tester), 0);

    // Under autoHideDelay, so this predates the next hide the tap rearms.
    await _tapVideoArea(tester);
    await tester.pump(const Duration(milliseconds: 10));
    expect(_barOpacity(tester), 1);
  });
}
