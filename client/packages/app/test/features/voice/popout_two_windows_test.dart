// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The main window and a pop-out as two views of one engine, as in the app:
/// each key belongs to the window that has the keyboard, and Flutter's focus
/// goes there with it.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async' show unawaited;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/popout/popout_view_focus.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/auto_watch_prefs.dart';
import 'popout_window_support.dart';
import 'voice_controller_harness.dart';

const _popOutViewId = 100;

class _SecondView extends TestFlutterView {
  _SecondView(TestFlutterView main)
    : super(
        view: main,
        platformDispatcher: main.platformDispatcher,
        display: main.display,
      );

  @override
  int get viewId => _popOutViewId;

  @override
  void render(ui.Scene scene, {Size? size}) {}

  @override
  void updateSemantics(ui.SemanticsUpdate update) {}
}

class _Native extends RegularWindowController {
  _Native() : super.empty();

  bool _active = false;

  set active(bool active) {
    _active = active;
    notifyListeners();
  }

  @override
  bool get isActivated => _active;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Rig {
  final native = _Native();
  final viewFocus = PopOutViewFocus();
  final composer = FocusNode();
  final fullScreen = ValueNotifier(true);
  late BuildContext page;

  FocusNode get focused => FocusManager.instance.primaryFocus!;

  bool get focusIsInPopOut =>
      focused.context!.findAncestorWidgetOfExactType<PopOutWindowView>() !=
      null;
}

Future<_Rig> _pump(WidgetTester tester) async {
  final rig = _Rig();
  rig.viewFocus.add(rig.native, viewId: _popOutViewId);
  addTearDown(rig.composer.dispose);
  // It would follow the next file's lifecycle changes in a shared isolate.
  addTearDown(() => WidgetsBinding.instance.removeObserver(rig.viewFocus));
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        voiceControllerProvider.overrideWith(
          (ref) => FixedVoiceController(
            ref,
            callOf([adaSharing, boSharing]),
            FakeSession(),
          ),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        builder: (_, child) => ViewAnchor(
          view: View(
            view: _SecondView(tester.view),
            child: ValueListenableBuilder(
              valueListenable: rig.fullScreen,
              builder: (_, full, _) => PopOutWindowView(
                feed: screenFeed(adaSharing),
                frame: PopOutFrame(
                  onMoveStart: () {},
                  onResizeStart: (_) {},
                  onClose: () {},
                  fullScreen: full,
                  onFullScreen: () => rig.fullScreen.value = !full,
                  hasFocus: () => rig.native.isActivated,
                ),
              ),
            ),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              rig.page = context;
              return TextField(focusNode: rig.composer, autofocus: true);
            },
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(rig.composer.hasPrimaryFocus, isTrue);
  return rig;
}

double _topShown(WidgetTester tester) =>
    tester.widget<AnimatedOpacity>(find.byKey(popOutTopScrimKey)).opacity;

/// A frame after the timer the focus is followed by; a plain pump runs none.
Future<void> _follow(WidgetTester tester) async {
  await tester.pump(Duration.zero);
  await tester.pump();
}

/// Closes the pop-out and lets the last key's hold on the controls run out.
Future<void> _rest(WidgetTester tester, _Rig rig) async {
  rig.viewFocus.remove(rig.native);
  await tester.pump(const Duration(seconds: 5));
}

/// Whether [rig] still hears of the app's lifecycle; ends that as well.
bool _stillListens(_Rig rig) =>
    WidgetsBinding.instance.removeObserver(rig.viewFocus);

void main() {
  setUp(autoWatchPrefs);

  testWidgets('typing in the main window leaves a full screen picture alone', (
    tester,
  ) async {
    final rig = await _pump(tester);
    for (final key in [LogicalKeyboardKey.space, LogicalKeyboardKey.enter]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(_topShown(tester), 0);
    }
    rig.native.active = true;
    await _follow(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(_topShown(tester), 1);
    await _rest(tester, rig);
  });

  testWidgets('Escape in the pop-out closes nothing in the main window, even '
      'with the focus still there', (tester) async {
    final rig = await _pump(tester);
    unawaited(
      showFullscreenVideo(
        rig.page,
        identity: boSharing.identity,
        label: 'Bo',
        kind: FullscreenVideoKind.screenShare,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final mainFullScreen = find.byKey(const ValueKey('dock'));
    expect(mainFullScreen, findsOneWidget);
    rig.native._active = true;

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(rig.fullScreen.value, isFalse);
    expect(mainFullScreen, findsOneWidget);

    rig.native._active = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(mainFullScreen, findsNothing);
    await _rest(tester, rig);
  });

  testWidgets('Tab and Enter work the buttons of the window in front', (
    tester,
  ) async {
    final rig = await _pump(tester);
    rig.native.active = true;
    await _follow(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(rig.focusIsInPopOut, isTrue, reason: '${rig.focused}');
    expect(_topShown(tester), 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(
      rig.fullScreen.value,
      isFalse,
      reason: 'the first one is the way out',
    );
    await _rest(tester, rig);
  });

  testWidgets('the main window has its text field back afterwards', (
    tester,
  ) async {
    final rig = await _pump(tester);
    rig.native.active = true;
    await _follow(tester);
    expect(rig.composer.hasFocus, isFalse);
    rig.native.active = false;
    await _follow(tester);
    expect(rig.composer.hasPrimaryFocus, isTrue);

    rig.native.active = true;
    await _follow(tester);
    rig.viewFocus.remove(rig.native);
    await _follow(tester);
    expect(rig.composer.hasPrimaryFocus, isTrue, reason: 'it was closed');
    expect(_stillListens(rig), isFalse, reason: 'no pop-out is left');
    await _rest(tester, rig);
  });

  group('with the lifecycle the main window reports', () {
    void report(WidgetTester tester, ui.AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);

    Future<_Rig> onLinux(WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      FocusManager.instance.listenToApplicationLifecycleChangesIfSupported();
      debugDefaultTargetPlatformOverride = null;
      report(tester, ui.AppLifecycleState.resumed);
      addTearDown(() => report(tester, ui.AppLifecycleState.resumed));
      return _pump(tester);
    }

    for (final popOutFirst in [true, false]) {
      testWidgets('the focus arrives when the pop-out is told '
          '${popOutFirst ? 'first' : 'last'}', (tester) async {
        final rig = await onLinux(tester);
        if (popOutFirst) {
          rig.native.active = true;
          await _follow(tester);
        }
        report(tester, ui.AppLifecycleState.inactive);
        await _follow(tester);
        if (!popOutFirst) rig.native.active = true;
        await _follow(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(rig.focusIsInPopOut, isTrue, reason: '${rig.focused}');

        if (popOutFirst) {
          rig.native.active = false;
          await _follow(tester);
        }
        report(tester, ui.AppLifecycleState.resumed);
        await _follow(tester);
        if (!popOutFirst) rig.native.active = false;
        await _follow(tester);
        expect(rig.composer.hasPrimaryFocus, isTrue);
        await _rest(tester, rig);
      });
    }

    testWidgets('the last pop-out closed behind another app still gives it '
        'back', (tester) async {
      final rig = await onLinux(tester);
      rig.native.active = true;
      report(tester, ui.AppLifecycleState.inactive);
      await _follow(tester);
      rig.native.active = false;
      rig.viewFocus.remove(rig.native);
      await _follow(tester);
      expect(rig.composer.hasFocus, isFalse);
      report(tester, ui.AppLifecycleState.resumed);
      await _follow(tester);
      expect(rig.composer.hasPrimaryFocus, isTrue);
      expect(_stillListens(rig), isFalse);
      await _rest(tester, rig);
    });

    testWidgets('another app in front leaves the main window without it', (
      tester,
    ) async {
      final rig = await onLinux(tester);
      rig.native.active = true;
      report(tester, ui.AppLifecycleState.inactive);
      await _follow(tester);
      rig.native.active = false;
      await _follow(tester);
      expect(rig.composer.hasFocus, isFalse);
      report(tester, ui.AppLifecycleState.resumed);
      await _follow(tester);
      expect(rig.composer.hasPrimaryFocus, isTrue);
      await _rest(tester, rig);
    });
  });
}
