// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A shared screen with sound carries its own volume control, on the share
/// tile and in the pop-out player, apart from the sharer's voice.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_app/src/features/voice/widgets/share_stage_grid.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/menu_gestures.dart';
import '../../ui_snapshot_fonts.dart' show loadRealFonts;
import '../../ui_snapshot_support.dart' show snapshotBoundary, writeSnapshot;
import 'voice_controller_harness.dart';

class _SoundSession extends FakeSession {
  _SoundSession({required this.sound, this.onScreenVolume});

  final bool sound;
  final void Function(double volume)? onScreenVolume;

  @override
  bool hasScreenAudio(String identity) => sound;

  @override
  Future<void> setScreenVolumeFor(String identity, double volume) async =>
      onScreenVolume?.call(volume);
}

VoiceParticipant _sharer({bool isLocal = false}) => VoiceParticipant(
  identity: isLocal ? 'me' : 'u-ada',
  name: isLocal ? 'Me' : 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: isLocal,
  isScreenSharing: true,
);

Future<void> _pumpTile(
  WidgetTester tester, {
  required bool sound,
  required VoiceParticipant sharer,
  void Function(double volume)? onScreenVolume,
}) async {
  final harness = VoiceHarness();
  addTearDown(harness.dispose);
  final controller = harness.controllerWith(
    _SoundSession(sound: sound, onScreenVolume: onScreenVolume),
    voiceApi(),
  );
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        // The app chrome's own transparent Material, which a dialog's slider needs above it.
        builder: (context, child) =>
            Material(type: MaterialType.transparency, child: child),
        home: Scaffold(
          body: Builder(
            builder: (context) => SizedBox(
              width: 640,
              height: 360,
              child: shareStageTile(context, sharer, controller),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The slider in the open menu; a hovering pointer also brings up the strip's own.
final _stage = find.byType(ScreenShareStage);

final _menuSlider = find.descendant(
  of: find.bySubtype<AppMenu>(),
  matching: find.bySubtype<AppSlider>(),
);

void main() {
  testWidgets('a share with sound shows its volume slider right in the menu', (
    tester,
  ) async {
    await _pumpTile(tester, sound: true, sharer: _sharer());

    await rightClickMenu(tester, _stage);

    expect(find.text('Stream volume'), findsOneWidget);
    expect(_menuSlider, findsOneWidget);
    expect(find.text("Ada's screen audio"), findsNothing);
  });

  testWidgets('the menu slider has a track of a usable length', (tester) async {
    await _pumpTile(tester, sound: true, sharer: _sharer());

    await rightClickMenu(tester, _stage);

    expect(tester.getSize(_menuSlider).width, greaterThanOrEqualTo(150));
  });

  testWidgets('dragging the menu slider sets that share\'s volume', (
    tester,
  ) async {
    final volumes = <double>[];
    await _pumpTile(
      tester,
      sound: true,
      sharer: _sharer(),
      onScreenVolume: volumes.add,
    );

    await rightClickMenu(tester, _stage);
    await tester.drag(_menuSlider, const Offset(-60, 0));
    await tester.pumpAndSettle();

    expect(volumes, isNotEmpty);
    expect(volumes.last, lessThan(1));
  });

  testWidgets('the menu slider takes the arrow keys as soon as it opens', (
    tester,
  ) async {
    final volumes = <double>[];
    await _pumpTile(
      tester,
      sound: true,
      sharer: _sharer(),
      onScreenVolume: volumes.add,
    );

    await rightClickMenu(tester, _stage);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();

    expect(volumes, isNotEmpty);
    expect(volumes.last, lessThan(1));
  });

  testWidgets('a silent share offers no stream volume', (tester) async {
    await _pumpTile(tester, sound: false, sharer: _sharer());

    await rightClickMenu(tester, _stage);
    expect(find.text('Stream volume'), findsNothing);
    expect(find.text('Full screen'), findsOneWidget);
  });

  testWidgets('your own share offers no stream volume', (tester) async {
    await _pumpTile(tester, sound: true, sharer: _sharer(isLocal: true));

    await rightClickMenu(tester, _stage);
    expect(find.text('Stream volume'), findsNothing);
    expect(find.text('Full screen'), findsOneWidget);
  });

  for (final sound in [true, false]) {
    testWidgets('the pop-out player shows the stream volume: $sound', (
      tester,
    ) async {
      final harness = VoiceHarness();
      addTearDown(harness.dispose);
      harness.controllerWith(_SoundSession(sound: sound), voiceApi());
      tester.view.physicalSize = const Size(640, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: const PopOutWindowView(
              feed: (
                identity: 'u-ada',
                name: 'Ada',
                kind: FeedKind.screenShare,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(AppSlider), sound ? findsOneWidget : findsNothing);
    });
  }

  setUpAll(loadRealFonts);

  for (final size in const [Size(640, 360), Size(284, 160), Size(240, 427)]) {
    testWidgets('the pop-out bar is one row at ${size.width.round()}', (
      tester,
    ) async {
      final harness = VoiceHarness();
      addTearDown(harness.dispose);
      harness.controllerWith(_SoundSession(sound: true), voiceApi());
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: RepaintBoundary(
            key: snapshotBoundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildTheme(Brightness.dark, AppTokens.dark),
              home: PopOutWindowView(
                feed: const (
                  identity: 'u-ada',
                  name: 'Ada',
                  kind: FeedKind.screenShare,
                ),
                frame: PopOutFrame(
                  onMoveStart: () {},
                  onResizeStart: (_) {},
                  onClose: () {},
                  fullScreen: false,
                  onFullScreen: () {},
                  hasFocus: () => false,
                ),
              ),
            ),
          ),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: size.center(Offset.zero));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final mute = tester.getRect(
        find.bySemanticsLabel(RegExp(r'^(Unm|M)ute')),
      );
      final slider = tester.getRect(
        find.bySemanticsLabel('Stream volume').first,
      );
      final leave = tester.getRect(find.bySemanticsLabel('Leave call'));
      expect(slider.center.dy, closeTo(mute.center.dy, 1));
      expect(leave.center.dy, closeTo(mute.center.dy, 1));
      expect(mute.right, lessThanOrEqualTo(slider.left));
      expect(slider.right, lessThanOrEqualTo(leave.left));
      expect(slider.width, greaterThan(55), reason: 'still easy to set');
      expect(mute.left, greaterThan(0));
      expect(leave.right, lessThan(size.width));
      await writeSnapshot(tester, 'popout-bar-${size.width.round()}');
    });
  }
}
