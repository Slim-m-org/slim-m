// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pop-out with its controls shown, as a window and full screen, small and
/// large, and over a white picture in either theme. PNGs are written only under
/// SLIMM_UI_SNAPSHOTS=1; otherwise this asserts no overflow and that the bare
/// buttons at the top stand out from the picture.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/voice/popout_window_support.dart';
import '../features/voice/voice_controller_harness.dart';
import '../support/auto_watch_prefs.dart';
import '../support/mid_flight_capture.dart';
import '../ui_snapshot_support.dart';

const _wide = 16 / 9;
const _small = Size(240, 160);
const _large = Size(960, 540);
const _screen = Size(1024, 600);
const _bigScreen = Size(2560, 1440);

/// A share of [aspect], drawn whole as the real view draws one.
class _PictureSession extends FakeSession {
  _PictureSession(this.aspect, {this.white = false});

  final double aspect;
  final bool white;

  @override
  bool hasScreenAudio(String identity) => true;

  @override
  Widget screenShareViewFor(String identity) => Center(
    child: AspectRatio(
      aspectRatio: aspect,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: white ? Colors.white : null,
          gradient: white
              ? null
              : const LinearGradient(
                  colors: [
                    Color(0xFF3B6EA5),
                    Color(0xFFE8C26A),
                    Color(0xFFF4F4F0),
                  ],
                ),
        ),
      ),
    ),
  );
}

/// How far the brightest dot of [button] stands out from what lies behind it,
/// as painted; 3 is the least an icon should have.
Future<double> _contrast(WidgetTester tester, Finder button) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(snapshotBoundary),
  );
  final area = tester.getRect(button).deflate(4);
  final light = <double>[];
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    for (var y = area.top.ceil(); y < area.bottom.floor(); y++) {
      for (var x = area.left.ceil(); x < area.right.floor(); x++) {
        final at = (y * image.width + x) * 4;
        light.add(
          Color.fromARGB(
            255,
            bytes.getUint8(at),
            bytes.getUint8(at + 1),
            bytes.getUint8(at + 2),
          ).computeLuminance(),
        );
      }
    }
    image.dispose();
  });
  // Most of a button is not its icon, so the middle value is the background, and it may be the lighter one.
  final behind = ([...light]..sort())[light.length ~/ 2];
  double against(double ink) =>
      (math.max(ink, behind) + 0.05) / (math.min(ink, behind) + 0.05);
  return light.map(against).reduce(math.max);
}

void main() {
  setUpAll(loadRealFonts);
  setUp(autoWatchPrefs);

  for (final (name, size, full, aspect, focus, white, brightness) in const [
    ('window-small', _small, false, _wide, false, false, Brightness.dark),
    ('window-large', _large, false, _wide, false, false, Brightness.dark),
    ('full-small', _screen, true, _wide, false, false, Brightness.dark),
    ('full-large', _bigScreen, true, 4 / 3, false, false, Brightness.dark),
    ('full-focus', _screen, true, _wide, true, false, Brightness.dark),
    ('window-white-dark', _large, false, _wide, false, true, Brightness.dark),
    ('window-white-light', _large, false, _wide, false, true, Brightness.light),
    ('small-white-light', _small, false, _wide, false, true, Brightness.light),
    ('full-white-dark', _screen, true, _wide, false, true, Brightness.dark),
    ('full-white-light', _screen, true, _wide, false, true, Brightness.light),
  ]) {
    testWidgets('pop-out $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // As on a desktop from the start; the test platform waits for a first input.
      final focusManager = FocusManager.instance
        ..highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      addTearDown(
        () => focusManager.highlightStrategy = FocusHighlightStrategy.automatic,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            voiceControllerProvider.overrideWith(
              (ref) => FixedVoiceController(
                ref,
                callOf([adaSharing]),
                _PictureSession(aspect, white: white),
              ),
            ),
          ],
          child: RepaintBoundary(
            key: snapshotBoundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: brightness == Brightness.dark
                  ? buildTheme(Brightness.dark, AppTokens.dark)
                  : buildTheme(Brightness.light, AppTokens.light),
              home: PopOutWindowView(
                feed: screenFeed(adaSharing),
                frame: PopOutFrame(
                  onMoveStart: () {},
                  onResizeStart: (_) {},
                  onClose: () {},
                  fullScreen: full,
                  onFullScreen: () {},
                  hasFocus: () => false,
                ),
              ),
            ),
          ),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(size.center(Offset.zero));
      await tester.pump();
      if (focus) await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // The tooltip of a focused button comes a moment after its ring.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      await expectSettled(tester, 'popout-$name');
      await writeSnapshot(tester, 'popout-$name');
      expect(tester.takeException(), isNull);
      for (final button in [
        full ? 'Exit full screen' : 'Full screen',
        'Close pop-out',
      ]) {
        final contrast = await _contrast(tester, find.byTooltip(button));
        expect(contrast, greaterThan(3), reason: button);
      }
    });
  }
}
