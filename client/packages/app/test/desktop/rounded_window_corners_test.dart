// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Linux splash cuts its own corners out of a see-through window, so what
/// matters is the alpha it leaves there, read back from the painted pixels.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/startup_screen.dart';
import 'package:slimm_design_system/design_system.dart' show AppRadii;
import 'package:slimm_platform/platform.dart' show seesThrough;

const _size = Size(360, 260);
const _boundary = ValueKey('corner-capture');

Future<List<int> Function(int x, int y)> _alpha(
  WidgetTester tester,
  Widget splash,
  double scale,
) async {
  tester.view
    ..devicePixelRatio = scale
    ..physicalSize = _size * scale;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(RepaintBoundary(key: _boundary, child: splash));
  await tester.pump(const Duration(milliseconds: 400));
  final render = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  final bytes = await tester.runAsync(() async {
    final image = await render.toImage(pixelRatio: scale);
    return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  });
  final width = (_size.width * scale).round();
  final height = (_size.height * scale).round();
  int at(int x, int y) => bytes!.getUint8((y * width + x) * 4 + 3);
  // The same spot in all four corners, counted in from each.
  return (int x, int y) => [
    at(x, y),
    at(width - 1 - x, y),
    at(x, height - 1 - y),
    at(width - 1 - x, height - 1 - y),
  ];
}

void main() {
  final states = <String, Widget Function(ThemeMode mode)>{
    'loading': (mode) => StartupApp(rounded: true, themeMode: mode),
    'question': (mode) => StartupApp(
      rounded: true,
      themeMode: mode,
      prompt: StartupPrompt(
        title: 'The update did not install',
        detail: 'slim-m will open the version you have.',
        primaryLabel: 'Try again',
        onPrimary: () {},
        secondaryLabel: 'Continue',
        onSecondary: () {},
      ),
    ),
  };

  for (final MapEntry(key: name, value: splash) in states.entries) {
    for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
      for (final scale in const [1.0, 1.25, 2.0]) {
        testWidgets('$name, ${mode.name}, x$scale: all corners are round', (
          tester,
        ) async {
          final alpha = await _alpha(tester, splash(mode), scale);
          final radius = (AppRadii.window * scale).round();

          expect(alpha(0, 0), everyElement(0));
          expect(alpha(radius, radius), everyElement(255));
          expect(alpha(radius, 1), everyElement(255));
          // A soft edge: somewhere along the diagonal a pixel is partly covered.
          final diagonal = [for (var i = 0; i < radius; i++) alpha(i, i).first];
          final row = [for (var i = 0; i < radius; i++) alpha(i, 2).first];
          expect(
            [...diagonal, ...row].where((a) => a > 0 && a < 255),
            isNotEmpty,
          );
        });
      }
    }
  }

  testWidgets('a window that cannot be seen through keeps square corners', (
    tester,
  ) async {
    final alpha = await _alpha(tester, const StartupApp(), 1);
    expect(alpha(0, 0), everyElement(255));
  });

  test('the runner rounds the shadow to the splash\'s own radius', () {
    final runner = File('linux/runner/splash_corners.cc').readAsStringSync();
    expect(runner, contains('border-radius: ${AppRadii.window.toInt()}px'));
  });

  test('only the runner\'s own word makes the window see-through', () {
    expect(seesThrough({'SLIMM_WINDOW_SEE_THROUGH': '1'}), isTrue);
    expect(seesThrough({'SLIMM_WINDOW_SEE_THROUGH': '0'}), isFalse);
    expect(seesThrough(const {}), isFalse);
  });
}
