// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Full screen video carries the call screen's own dock, folded behind a
/// handle so nothing covers the picture, and a share's volume beside it.
library;

import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAnimatedOpacity, RendererBinding;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_call_controls.dart'
    show CallDockButton;
import 'package:slimm_app/src/features/voice/widgets/stream_controls_reveal.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_volume_pill.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

// A fixed run of frames long enough for a menu or fade to finish, without waiting on a ticker that may never stop.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

class _SoundSession extends FakeSession {
  @override
  bool hasScreenAudio(String identity) => true;
}

class _ToggleSession extends FakeSession {
  bool sound = true;

  @override
  bool hasScreenAudio(String identity) => sound;
}

class _SilentSession extends FakeSession {
  @override
  bool hasScreenAudio(String identity) => false;
}

VoiceParticipant _ada({bool isLocal = false, bool camera = false}) =>
    VoiceParticipant(
      identity: isLocal ? 'me' : 'u-ada',
      name: 'Ada',
      isSpeaking: false,
      isMuted: false,
      isLocal: isLocal,
      isScreenSharing: !camera,
      isCameraOn: camera,
    );

Future<FakeVoiceController> _open(
  WidgetTester tester, {
  bool sound = true,
  bool isLocal = false,
  bool camera = false,
  Size window = const Size(1200, 800),
  VoiceSession? session,
  bool accessible = false,
}) async {
  tester.view.physicalSize = window;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final ada = _ada(isLocal: isLocal, camera: camera);
  late FakeVoiceController controller;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        voiceControllerProvider.overrideWith(
          (ref) => controller = FakeVoiceController(
            ref,
            recording: true,
            session: session ?? (sound ? _SoundSession() : _SilentSession()),
            initial: VoiceState(
              channelId: 'c-main',
              state: VoiceSessionState.connected,
              participants: [ada],
            ),
          ),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQueryData.fromView(
            View.of(context),
          ).copyWith(accessibleNavigation: accessible),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showFullscreenVideo(
              context,
              identity: ada.identity,
              label: "Ada's screen",
              kind: camera
                  ? FullscreenVideoKind.camera
                  : FullscreenVideoKind.screenShare,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await _settle(tester);
  return controller;
}

final _mic = find.byIcon(AppIcons.mic);
final _deafen = find.byIcon(AppIcons.headphones);
final _slider = find.bySubtype<AppSlider>();

void main() {
  testWidgets('the dock starts folded, so a tap at the bottom does nothing', (
    tester,
  ) async {
    final controller = await _open(tester);
    expect(find.byTooltip('Show controls'), findsOneWidget);
    await tester.tap(_mic, warnIfMissed: false);
    expect(controller.calls, isEmpty);
  });

  testWidgets('the handle shows the whole call dock, Leave included', (
    tester,
  ) async {
    final controller = await _open(tester);
    await _reveal(tester);
    expect(find.byKey(FullscreenVideoDock.dockKey), findsOneWidget);
    expect(find.byIcon(AppIcons.leaveCall), findsOneWidget);

    await tester.tap(_mic);
    await tester.tap(_deafen);
    expect(controller.calls, ['mute', 'deafen']);

    await tester.tap(find.byTooltip('Hide controls'));
    await _settle(tester);
    expect(find.byTooltip('Show controls'), findsOneWidget);
  });

  testWidgets('a remote share with sound offers its volume', (tester) async {
    await _open(tester);
    expect(_slider, findsOneWidget);
  });

  for (final (name, sound, isLocal, camera) in [
    ('a silent share', false, false, false),
    ('your own share', true, true, false),
    ('a camera', true, false, true),
  ]) {
    testWidgets('$name has no volume', (tester) async {
      await _open(tester, sound: sound, isLocal: isLocal, camera: camera);
      expect(_slider, findsNothing);
    });
  }

  testWidgets('the dock sits centred along the bottom edge', (tester) async {
    await _open(tester, sound: false);
    await _reveal(tester);
    final dock = tester.getRect(find.byKey(FullscreenVideoDock.dockKey));
    const window = Size(1200, 800);
    expect(window.height - dock.bottom, lessThan(48));
    expect((dock.center.dx - window.width / 2).abs(), lessThan(8));
  });

  testWidgets('dragging the volume holds the header up', (tester) async {
    await _open(tester);
    final drag = await tester.startGesture(tester.getCenter(_slider));
    await drag.moveBy(const Offset(-40, 0));
    await tester.pump(kStreamControlsTouchHold * 2);
    expect(find.text("Ada's screen"), findsOneWidget);

    await drag.up();
    await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
    await tester.pump();
    expect(find.text("Ada's screen"), findsNothing);
    expect(_slider, findsNothing);
  });

  testWidgets(
    'a resting mouse lets the header, the dock tab and the cursor go',
    (tester) async {
      await _open(tester, sound: false);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 300));
      await mouse.moveTo(const Offset(610, 300));
      await tester.pump();
      expect(find.text("Ada's screen"), findsOneWidget);
      expect(_handleOpacity(tester), 1);

      await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
      await _settle(tester);
      expect(find.text("Ada's screen"), findsNothing);
      expect(_handleOpacity(tester), 0);
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.none,
      );

      await mouse.moveTo(const Offset(640, 320));
      await _settle(tester);
      expect(find.text("Ada's screen"), findsOneWidget);
      expect(_handleOpacity(tester), 1);
    },
  );

  testWidgets(
    'a tap where the faded tab sits brings the controls back, not the dock',
    (tester) async {
      await _open(tester, sound: false);
      await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
      await _settle(tester);
      expect(find.text("Ada's screen"), findsNothing);
      expect(_handleOpacity(tester), 0);

      await tester.tapAt(tester.getCenter(find.byTooltip('Show controls')));
      await _settle(tester);
      expect(find.text("Ada's screen"), findsOneWidget);
      expect(
        find.byKey(FullscreenVideoDock.dockKey).hitTestable(),
        findsNothing,
      );
    },
  );

  testWidgets('a mouse resting on the header keeps it up', (tester) async {
    await _open(tester, sound: false);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 300));
    await mouse.moveTo(tester.getCenter(find.text("Ada's screen")));
    await tester.pump();
    await tester.pump(kStreamControlsTouchHold * 2);
    await _settle(tester);
    expect(find.text("Ada's screen"), findsOneWidget);
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      isNot(SystemMouseCursors.none),
    );
  });

  testWidgets('the dock tab fades out over its animation instead of popping', (
    tester,
  ) async {
    await _open(tester, sound: false);
    await tester.pump(kStreamControlsTouchHold - const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 90));
    final fade = tester
        .renderObject<RenderAnimatedOpacity>(
          find.descendant(
            of: find.byTooltip('Show controls'),
            matching: find.bySubtype<AnimatedOpacity>(),
          ),
        )
        .opacity
        .value;
    expect(fade, greaterThan(0));
    expect(fade, lessThan(1));
  });

  testWidgets(
    'a mouse on the volume pill that goes away does not pin the view',
    (tester) async {
      final session = _ToggleSession();
      final controller = await _open(tester, session: session);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 300));
      await mouse.moveTo(tester.getCenter(find.bySubtype<StreamVolumePill>()));
      await tester.pump();
      session.sound = false;
      controller.update(
        (s) => VoiceState(
          channelId: s.channelId,
          state: s.state,
          participants: [_ada()],
        ),
      );
      await tester.pump();
      expect(find.bySubtype<StreamVolumePill>(), findsNothing);

      await mouse.moveTo(const Offset(600, 300));
      await tester.pump();
      await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
      await _settle(tester);
      expect(find.text("Ada's screen"), findsNothing);
    },
  );

  testWidgets('a screen reader keeps the controls up however long it idles', (
    tester,
  ) async {
    await _open(tester, sound: false, accessible: true);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 300));
    await mouse.moveTo(const Offset(610, 300));
    await tester.pump(kStreamControlsTouchHold * 2);
    await _settle(tester);
    expect(find.text("Ada's screen"), findsOneWidget);
  });

  testWidgets('Escape still leaves after the tab was clicked and went idle', (
    tester,
  ) async {
    await _open(tester, sound: false);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 300));
    await mouse.moveTo(tester.getCenter(find.byTooltip('Show controls')));
    await mouse.down(tester.getCenter(find.byTooltip('Show controls')));
    await mouse.up();
    await _settle(tester);
    await mouse.moveTo(const Offset(600, 300));
    await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
    await _settle(tester);
    expect(find.text("Ada's screen"), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byTooltip('Show controls'), findsNothing);
  });

  testWidgets('a key press brings the controls back once they idled out', (
    tester,
  ) async {
    // A camera has nothing to focus, so only the key itself can bring them back.
    await _open(tester, sound: false, camera: true);
    await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
    await _settle(tester);
    expect(find.text("Ada's screen"), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await _settle(tester);
    expect(find.text("Ada's screen"), findsOneWidget);
  });

  testWidgets(
    'a letter key, such as push to talk, leaves idle controls hidden',
    (tester) async {
      await _open(tester, sound: false);
      await tester.pump(kStreamControlsTouchHold + const Duration(seconds: 1));
      await _settle(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await _settle(tester);
      expect(find.text("Ada's screen"), findsNothing);
    },
  );

  testWidgets('closing with nothing above fades the page out', (tester) async {
    await _open(tester, sound: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byTooltip('Show controls'), findsOneWidget);

    await _settle(tester);
    expect(find.byTooltip('Show controls'), findsNothing);
  });

  testWidgets('a share that ends under an open sheet closes the video page, '
      'not the sheet', (tester) async {
    final controller = await _open(tester, sound: false);
    final navigator = Navigator.of(
      tester.element(find.byTooltip('Show controls')),
      rootNavigator: true,
    );
    unawaited(
      navigator.push(
        PageRouteBuilder<void>(
          opaque: false,
          pageBuilder: (_, _, _) => const Text('a sheet'),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('a sheet'), findsOneWidget);

    controller.set(
      const VoiceState(
        channelId: 'c-main',
        state: VoiceSessionState.connected,
        participants: [],
      ),
    );
    await _settle(tester);

    expect(find.byTooltip('Show controls'), findsNothing);
    expect(find.text('a sheet'), findsOneWidget);
  });

  testWidgets('on a phone the dock buttons are 44 point targets', (
    tester,
  ) async {
    await _open(tester, window: const Size(390, 844));
    await _reveal(tester);
    final size = tester.getSize(
      find.ancestor(of: _mic, matching: find.bySubtype<CallDockButton>()),
    );
    expect(size.width, greaterThanOrEqualTo(AppSizes.rowTouch));
    expect(size.height, greaterThanOrEqualTo(AppSizes.rowTouch));
  });
}

Future<void> _reveal(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Show controls'));
  await _settle(tester);
}

double _handleOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find.descendant(
        of: find.byTooltip('Show controls'),
        matching: find.bySubtype<AnimatedOpacity>(),
      ),
    )
    .opacity;
