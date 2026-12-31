// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pop-out's full screen: its button, keys and double click, what a full
/// screen window leaves out, and that each window has a state of its own.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart' show ResizeEdge;
import 'package:slimm_app/src/features/voice/providers/popout_window.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_picture_surface.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_controls_reveal.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/auto_watch_prefs.dart';
import '../../ui_snapshot_support.dart';
import 'popout_window_support.dart';
import 'voice_controller_harness.dart';

class _SoundSession extends FakeSession {
  @override
  bool hasScreenAudio(String identity) => true;
}

/// A window that does what it is asked, and counts it.
class _Window {
  final fullScreen = ValueNotifier(false);
  bool focused = true;
  int moves = 0;
  final resizes = <ResizeEdge>[];

  PopOutFrame frame(bool full) => PopOutFrame(
    onMoveStart: () => moves++,
    onResizeStart: resizes.add,
    onClose: () {},
    fullScreen: full,
    onFullScreen: () => fullScreen.value = !fullScreen.value,
    hasFocus: () => focused,
  );
}

Future<(_Window, ProviderContainer)> _pump(
  WidgetTester tester, {
  bool full = false,
}) async {
  final window = _Window()..fullScreen.value = full;
  final container = ProviderContainer(
    overrides: [
      voiceControllerProvider.overrideWith(
        (ref) =>
            FixedVoiceController(ref, callOf([adaSharing]), _SoundSession()),
      ),
    ],
  );
  addTearDown(container.dispose);
  tester.view.physicalSize = const Size(640, 400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: ValueListenableBuilder(
          valueListenable: window.fullScreen,
          builder: (_, full, _) => PopOutWindowView(
            feed: screenFeed(adaSharing),
            frame: window.frame(full),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (window, container);
}

const _middle = Offset(300, 200);
const _rest = Duration(milliseconds: 250);

Future<TestGesture> _mouseAt(WidgetTester tester, Offset at) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  await mouse.moveTo(at);
  await tester.pump(_rest);
  return mouse;
}

Future<void> _click(TestGesture mouse, Offset at) async {
  await mouse.down(at);
  await mouse.up();
}

/// Waits out the idle time, then the fade.
Future<void> _idle(WidgetTester tester) async {
  await tester.pump(kStreamControlsTouchHold);
  await tester.pump(_rest);
}

Finder get _enter => find.byTooltip('Full screen');
Finder get _leave => find.byTooltip('Exit full screen');

MouseCursor? _cursor(WidgetTester tester) =>
    RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);

void main() {
  setUp(autoWatchPrefs);

  testWidgets('the button beside Close enters and leaves full screen', (
    tester,
  ) async {
    final (window, _) = await _pump(tester);
    await _mouseAt(tester, _middle);
    final close = tester.getRect(find.byTooltip('Close pop-out'));
    final button = tester.getRect(_enter);
    expect(button.center.dy, close.center.dy);
    expect(button.right, lessThanOrEqualTo(close.left));

    await tester.tap(_enter);
    await tester.pump();
    expect(window.fullScreen.value, isTrue);
    expect(_enter, findsNothing);
    await tester.tap(_leave);
    await tester.pump();
    expect(window.fullScreen.value, isFalse);
    expect(window.moves, 0);
  });

  for (final (full, name) in [
    (true, 'Exit full screen'),
    (false, 'Full screen'),
  ]) {
    testWidgets('a screen reader hears "$name" with no pointer near', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await _pump(tester, full: full);
      await _idle(tester);
      expect(find.bySemanticsLabel(name), findsAtLeast(1));
      semantics.dispose();
    });
  }

  testWidgets('a full screen window has no drag area and no edges', (
    tester,
  ) async {
    final (window, _) = await _pump(tester, full: true);
    expect(find.byKey(popOutDragRegionKey), findsNothing);
    for (final at in const [_middle, Offset(1, 1), Offset(639, 200)]) {
      final gesture = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(40, 40));
      await gesture.up();
    }
    expect(window.moves, 0);
    expect(window.resizes, isEmpty);
    expect(window.fullScreen.value, isTrue);
  });

  group('a double click on the picture', () {
    testWidgets('toggles full screen and never starts a drag', (tester) async {
      final (window, _) = await _pump(tester);
      final mouse = await _mouseAt(tester, _middle);
      await _click(mouse, _middle);
      expect(window.fullScreen.value, isFalse);
      await _click(mouse, _middle + const Offset(1, 1));
      await tester.pump();
      expect(window.fullScreen.value, isTrue);

      await _click(mouse, _middle);
      await _click(mouse, _middle);
      await tester.pump();
      expect(window.fullScreen.value, isFalse);
      expect(window.moves, 0);
    });

    testWidgets('may shake where there is nothing to drag', (tester) async {
      final (window, _) = await _pump(tester, full: true);
      final mouse = await _mouseAt(tester, _middle);
      for (var i = 0; i < 2; i++) {
        await mouse.down(_middle);
        await mouse.moveBy(const Offset(5, 0));
        await mouse.up();
      }
      expect(window.fullScreen.value, isFalse);
    });

    testWidgets('a third click does not undo it', (tester) async {
      final (window, _) = await _pump(tester);
      final mouse = await _mouseAt(tester, _middle);
      for (var i = 0; i < 3; i++) {
        await _click(mouse, _middle);
      }
      expect(window.fullScreen.value, isTrue);
    });

    testWidgets('two slow, two distant or two right clicks do nothing', (
      tester,
    ) async {
      final (window, _) = await _pump(tester);
      final mouse = await _mouseAt(tester, _middle);
      await _click(mouse, _middle);
      await tester.pump(const Duration(milliseconds: 400));
      await _click(mouse, _middle);
      await _click(mouse, _middle + const Offset(60, 0));
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(
          _middle,
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
      }
      expect(window.fullScreen.value, isFalse);
      expect(window.moves, 0);
    });

    testWidgets('a click and then a drag moves the window at once', (
      tester,
    ) async {
      final (window, _) = await _pump(tester);
      final mouse = await _mouseAt(tester, _middle);
      await _click(mouse, _middle);
      await mouse.down(_middle);
      await mouse.moveBy(const Offset(6, 0));
      expect(window.moves, 1);
      await mouse.up();
      expect(window.fullScreen.value, isFalse);
      await _click(mouse, _middle);
      expect(window.fullScreen.value, isFalse);
    });

    testWidgets('on a button is only that button', (tester) async {
      final (window, _) = await _pump(tester, full: true);
      final mouse = await _mouseAt(tester, _middle);
      final mute = tester.getCenter(find.byTooltip('Mute'));
      await mouse.moveTo(mute);
      await _click(mouse, mute);
      await _click(mouse, mute);
      expect(window.fullScreen.value, isTrue);
    });
  });

  group('keys', () {
    testWidgets('Escape leaves full screen and does nothing in a window', (
      tester,
    ) async {
      final (window, _) = await _pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(window.fullScreen.value, isFalse);
      window.fullScreen.value = true;
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(window.fullScreen.value, isFalse);
    });

    testWidgets('F enters and leaves, a chord with it does not', (
      tester,
    ) async {
      final (window, _) = await _pump(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(window.fullScreen.value, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      expect(window.fullScreen.value, isTrue);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      expect(window.fullScreen.value, isFalse);
    });

    testWidgets('F held to talk stays push to talk', (tester) async {
      final (window, container) = await _pump(tester);
      final settings = container.read(voiceSettingsControllerProvider.notifier);
      await settings.setPushToTalkKey(LogicalKeyboardKey.keyF);
      await settings.setPushToTalkEnabled(true);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      expect(window.fullScreen.value, isFalse);
    });

    testWidgets('a key pressed in another window is not for this one', (
      tester,
    ) async {
      final (window, _) = await _pump(tester, full: true);
      window.focused = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      expect(window.fullScreen.value, isTrue);
    });
  });

  group('controls over a full screen picture', () {
    testWidgets('go with the pointer after a rest and come back on a move', (
      tester,
    ) async {
      await _pump(tester, full: true);
      final mouse = await _mouseAt(tester, _middle);
      expect(_leave.hitTestable(), findsOneWidget);
      await _idle(tester);
      expect(_leave.hitTestable(), findsNothing);
      expect(_cursor(tester), SystemMouseCursors.none);
      await mouse.moveBy(const Offset(5, 0));
      await tester.pump(_rest);
      expect(_leave.hitTestable(), findsOneWidget);
      expect(_cursor(tester), isNot(SystemMouseCursors.none));
    });

    testWidgets('go when the pointer has not moved since full screen began', (
      tester,
    ) async {
      final (window, _) = await _pump(tester);
      await _mouseAt(tester, _middle);
      window.fullScreen.value = true;
      await tester.pump(_rest);
      expect(_leave.hitTestable(), findsOneWidget);
      await _idle(tester);
      expect(_leave.hitTestable(), findsNothing);
    });

    testWidgets('stay in an ordinary window for as long as the pointer does', (
      tester,
    ) async {
      final (window, _) = await _pump(tester, full: true);
      final mouse = await _mouseAt(tester, _middle);
      window.fullScreen.value = false;
      await tester.pump();
      await mouse.moveBy(const Offset(5, 0));
      await _idle(tester);
      expect(_enter.hitTestable(), findsOneWidget);
    });

    for (final (name, control) in <(String, Finder Function())>[
      ('a button', () => find.byTooltip('Leave call')),
      ('the volume', () => find.byIcon(AppIcons.speaker)),
    ]) {
      testWidgets('stay while the pointer rests on $name', (tester) async {
        await _pump(tester, full: true);
        final mouse = await _mouseAt(tester, _middle);
        await mouse.moveTo(tester.getCenter(control()));
        await tester.pump(_rest);
        await _idle(tester);
        expect(_leave.hitTestable(), findsOneWidget);
      });
    }

    testWidgets('come with Tab and stay while the keyboard is on them', (
      tester,
    ) async {
      await _pump(tester, full: true);
      expect(_leave.hitTestable(), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump(_rest);
      await _idle(tester);
      expect(_leave.hitTestable(), findsOneWidget);
    });
  });

  group('the host', () {
    setUpAll(loadRealFonts);

    Future<PopOutRig> twoOut(WidgetTester tester) async {
      final rig = await pumpPopOut(
        tester,
        supported: true,
        who: [adaSharing, boSharing],
      );
      final feeds = rig.container.read(popOutFeedsProvider.notifier);
      feeds.open(screenFeed(adaSharing));
      feeds.open(screenFeed(boSharing));
      await tester.pump();
      return rig;
    }

    Future<void> show(WidgetTester tester, PopOutRig rig, Widget content) =>
        tester.pumpWidget(
          UncontrolledProviderScope(
            container: rig.container,
            child: MaterialApp(
              theme: buildTheme(Brightness.dark, AppTokens.dark),
              home: content,
            ),
          ),
        );

    testWidgets('asks only the window whose button was pressed, and the '
        'button says what the window is', (tester) async {
      final rig = await twoOut(tester);
      final [ada, bo] = rig.windows;
      await show(tester, rig, ada.content);
      await _mouseAt(tester, _middle);
      await tester.tap(_enter);
      await tester.pump();
      expect(ada.fullScreenAsked, [true]);
      expect(bo.fullScreenAsked, isEmpty);
      expect(_enter, findsOneWidget, reason: 'nothing has changed yet');

      ada.fullScreen.value = true;
      await tester.pump();
      expect(_leave, findsOneWidget);
      await tester.tap(_leave);
      expect(ada.fullScreenAsked, [true, false]);

      ada.fullScreen.value = false;
      await tester.pump();
      expect(_enter, findsOneWidget, reason: 'the window manager ended it');
      await teardownFixture(tester, rig.container, rig.db);
    });

    testWidgets('two windows are each in a state of their own', (tester) async {
      final rig = await twoOut(tester);
      rig.windows.first.fullScreen.value = true;
      await show(tester, rig, rig.windows.last.content);
      await tester.pump();
      expect(_enter, findsOneWidget);
      expect(_leave, findsNothing);
      await teardownFixture(tester, rig.container, rig.db);
    });
  });
}
