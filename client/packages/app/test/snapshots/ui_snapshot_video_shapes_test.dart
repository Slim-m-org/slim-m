// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Upright, square and wide videos in a conversation, with their control bar up, at phone and desktop width in both themes. PNGs are written only
/// under SLIMM_UI_SNAPSHOTS=1; otherwise this asserts a clean layout.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/messages/providers/video_volume.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/messages/attachment_video_rig.dart';
import '../ui_snapshot_support.dart';

const _shapes = {
  'upright': Size(1080, 1920),
  'square': Size(1080, 1080),
  'wide': Size(1920, 1080),
  // Its message does not say its size, so it is learned with the reader there.
  'learned': Size(1080, 1920),
};

void main() {
  setUpAll(() async {
    MediaKit.ensureInitialized();
    await loadRealFonts();
  });

  for (final window in const [Size(390, 844), Size(1280, 800)]) {
    for (final MapEntry(key: shape, value: pixels) in _shapes.entries) {
      final width = window.width.round();
      testWidgets('$shape at $width (dark+light)', (tester) async {
        tester.view.physicalSize = window;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final rig = VideoRig(drawnSize: pixels, controls: true);
        Widget build(String theme) => videoTranscript(
          rig,
          controller: controller,
          count: 14,
          videos: {
            'm12': [
              videoOf(
                'clip',
                width: shape == 'learned' ? null : pixels.width.round(),
                height: shape == 'learned' ? null : pixels.height.round(),
              ),
            ],
          },
          theme: snapshotThemeData(theme),
          boundary: snapshotBoundary,
        );
        await tester.pumpWidget(build('dark'));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }
        rig.players.single.reportSize(
          pixels.width.round(),
          pixels.height.round(),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }
        final picture = find.byKey(VideoRig.picture);
        if (window.width > 600) {
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(tester.getCenter(picture));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }
        await checkDarkThenLight(tester, build, (theme) async {
          expect(tester.takeException(), isNull);
          expect(find.byKey(VideoRig.picture), findsOneWidget);
          await writeSnapshot(tester, 'video-$shape-$width-$theme');
        });
      });
    }
  }

  // A phone upright with the size not sent, and one on its side with it sent.
  for (final (window, sent) in const [
    (Size(390, 844), false),
    (Size(844, 390), true),
  ]) {
    final width = window.width.round();
    testWidgets('muted at $width (dark+light)', (tester) async {
      SharedPreferences.setMockInitialValues({videoMutedKey: true});
      tester.view.physicalSize = window;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final rig = VideoRig(drawnSize: _shapes['upright']!, controls: true);
      Widget build(String theme) => AppTouchTargets(
        enabled: true,
        child: videoTranscript(
          rig,
          controller: controller,
          count: 14,
          videos: {
            'm12': [
              videoOf(
                'clip',
                width: sent ? 1080 : null,
                height: sent ? 1920 : null,
              ),
            ],
          },
          theme: snapshotThemeData(theme),
          boundary: snapshotBoundary,
        ),
      );
      await tester.pumpWidget(build('dark'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      rig.players.single.reportSize(1080, 1920);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      await checkDarkThenLight(tester, build, (theme) async {
        expect(tester.takeException(), isNull);
        await writeSnapshot(tester, 'video-muted-$width-$theme');
      });
    });
  }
}
