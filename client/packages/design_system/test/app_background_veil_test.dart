// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The side lists' own fade and the conversation's fade toward its bottom:
/// unchanged without them, readable everywhere with them, painted once.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

const _box = Size(300, 200);
const _listWidth = 60;
const _shot = Key('shot');

Future<ui.Image> _stripes() {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (var i = 0; i < 6; i++) {
    canvas.drawRect(
      Rect.fromLTWH(i * 50.0, 0, 50, 200),
      Paint()..color = HSVColor.fromAHSV(1, i * 60.0, 0.8, 0.7).toColor(),
    );
  }
  return recorder.endRecording().toImage(300, 200);
}

Future<ui.Image> _flat(Color colour) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(Offset.zero & _box, Paint()..color = colour);
  return recorder.endRecording().toImage(300, 200);
}

/// A side list and a conversation over [picture], as the shell stacks them.
Widget _shell(
  AppTokens t,
  ui.Image picture,
  AppBackgroundStyle style, {
  required bool veiled,
  Widget child = const SizedBox.expand(),
}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox.fromSize(
          size: _box,
          child: RepaintBoundary(
            key: _shot,
            child: Stack(
              fit: StackFit.expand,
              children: [
                AppBackgroundLayer(
                    image: picture, style: style, base: t.surfaceBase),
                AppBackgroundScope.active(
                  veil: veiled
                      ? AppBackgroundVeil(style: style, base: t.surfaceBase)
                      : null,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Builder(
                        builder: (context) => ColoredBox(
                          color: AppBackgroundScope.panelColor(
                              context, t.surfaceSunken),
                          child: SizedBox(width: _listWidth.toDouble()),
                        ),
                      ),
                      Expanded(
                        child: PaneSurface(color: t.surfaceBase, child: child),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

Future<Uint8List> _pixels(WidgetTester tester) async {
  final boundary =
      tester.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage();
    return image.toByteData();
  });
  return bytes!.buffer.asUint8List();
}

Color _at(Uint8List pixels, int x, int y) {
  final i = (y * _box.width.toInt() + x) * 4;
  return Color.fromARGB(255, pixels[i], pixels[i + 1], pixels[i + 2]);
}

void main() {
  testWidgets('without the new fields every pixel is as before',
      (tester) async {
    final picture = (await tester.runAsync(_stripes))!;
    for (final t in themeBases.values) {
      for (final dim in const [0.0, 0.35, 0.8]) {
        final style =
            AppBackgroundStyle(dim: dim, vignette: dim == 0.35, blur: 0);
        await tester.pumpWidget(_shell(t, picture, style, veiled: false));
        final before = await _pixels(tester);
        await tester.pumpWidget(_shell(t, picture, style, veiled: true));
        expect(await _pixels(tester), before);
      }
    }
  });

  testWidgets('the side list and the conversation fade on their own',
      (tester) async {
    const t = AppTokens.dark;
    final picture = (await tester.runAsync(() => _flat(Colors.white)))!;
    double list(Uint8List p) => _at(p, 20, 100).computeLuminance();
    double chat(Uint8List p, int y) => _at(p, 200, y).computeLuminance();

    Future<Uint8List> shot(AppBackgroundStyle style) async {
      await tester.pumpWidget(_shell(t, picture, style, veiled: true));
      return _pixels(tester);
    }

    const even = AppBackgroundStyle(dim: 0.4, vignette: false, blur: 0);
    final plain = await shot(even);
    final quietList = await shot(const AppBackgroundStyle(
        dim: 0.4, vignette: false, blur: 0, panelDim: 0.8));
    final loudList = await shot(const AppBackgroundStyle(
        dim: 0.4, vignette: false, blur: 0, panelDim: 0.1));
    final fading = await shot(
        const AppBackgroundStyle(dim: 0.4, vignette: false, blur: 0, fade: 1));

    expect(list(quietList), lessThan(list(plain)));
    expect(list(loudList), greaterThan(list(plain)));
    expect(chat(quietList, 100), closeTo(chat(plain, 100), 0.004));
    expect(chat(loudList, 100), closeTo(chat(plain, 100), 0.004));
    expect(list(fading), closeTo(list(plain), 0.004));
    expect(chat(fading, 2), closeTo(chat(plain, 2), 0.004));
    final bottom = _at(fading, 200, 199);
    for (final (a, b) in [
      (bottom.r, t.surfaceBase.r),
      (bottom.g, t.surfaceBase.g),
      (bottom.b, t.surfaceBase.b),
    ]) {
      expect(a, closeTo(b, 2 / 255));
    }
  });

  testWidgets('a fade over a dark theme has no visible step', (tester) async {
    const style = AppBackgroundStyle(
        dim: 0.2, vignette: false, blur: 0, fade: 1, panelDim: 0.1);
    final picture =
        (await tester.runAsync(() => _flat(const Color(0xFF6A5A8C))))!;
    await tester
        .pumpWidget(_shell(AppTokens.trueBlack, picture, style, veiled: true));
    final pixels = await _pixels(tester);
    for (var y = 1; y < 200; y++) {
      final above = _at(pixels, 200, y - 1);
      final below = _at(pixels, 200, y);
      expect((above.r - below.r).abs(), lessThanOrEqualTo(2.1 / 255));
      expect((above.g - below.g).abs(), lessThanOrEqualTo(2.1 / 255));
      expect((above.b - below.b).abs(), lessThanOrEqualTo(2.1 / 255));
    }
  });

  test('text stays at AA at every height and in the lists, at the weakest', () {
    const ranges = [
      PictureRange.worst,
      PictureRange(Color(0xFF101418), Color(0xFFB0A090)),
      PictureRange(Color(0xFF6C6964), Color(0xFFF4EEE4)),
    ];
    for (final MapEntry(key: name, value: t) in themeBases.entries) {
      for (final range in ranges) {
        for (final panelDim in const [null, 0.0, 1.0]) {
          for (final fade in const [0.0, 0.3, 1.0]) {
            final style = AppBackgroundStyle.readable(
              t,
              ThemePicture(
                  dim: 0,
                  vignette: false,
                  blur: 0,
                  panelDim: panelDim,
                  fade: fade),
              range,
            );
            final veil = AppBackgroundVeil(style: style, base: t.surfaceBase);
            for (final picture in [range.darkest, range.lightest]) {
              final under = Color.lerp(picture, t.surfaceBase, style.layerDim)!;
              for (final text in [t.textPrimary, t.textSecondary]) {
                double ratio(Color over) =>
                    contrastRatio(text, Color.alphaBlend(over, under));
                expect(ratio(veil.panel(t.surfaceSunken)),
                    greaterThanOrEqualTo(4.49),
                    reason: '$name list');
                for (var i = 0; i <= 40; i++) {
                  expect(ratio(veil.chat(t.surfaceBase, i / 40)),
                      greaterThanOrEqualTo(4.49),
                      reason: '$name at ${i / 40}');
                }
              }
            }
          }
        }
      }
    }
  });

  testWidgets('scrolling the conversation never paints the fade again',
      (tester) async {
    final picture = (await tester.runAsync(_stripes))!;
    const style =
        AppBackgroundStyle(dim: 0.3, vignette: false, blur: 0, fade: 0.8);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(_shell(
      AppTokens.dark,
      picture,
      style,
      veiled: true,
      child: ListView(
        controller: scroll,
        children: [
          for (var i = 0; i < 50; i++) SizedBox(height: 40, child: Text('$i')),
        ],
      ),
    ));
    final fill = tester
        .renderObjectList<RenderRepaintBoundary>(find.descendant(
          of: find.byWidgetPredicate(
              (w) => w is PaneSurface && w.color == AppTokens.dark.surfaceBase),
          matching: find.byWidgetPredicate((w) =>
              w is RepaintBoundary &&
              w.child is CustomPaint &&
              (w.child! as CustomPaint).painter is AppBackgroundFadePainter),
        ))
        .single;
    final painted = fill.debugSymmetricPaintCount;
    for (var i = 1; i <= 5; i++) {
      scroll.jumpTo(i * 60.0);
      await tester.pump();
    }
    expect(fill.debugSymmetricPaintCount, painted);
  });

  testWidgets('a pane without a picture is opaque whatever the veil says',
      (tester) async {
    late Color pane;
    late Color list;
    await tester.pumpWidget(AppBackgroundScope(
      paneAlpha: null,
      veil: const AppBackgroundVeil(
        style: AppBackgroundStyle(
            dim: 0, vignette: false, blur: 0, panelDim: 0.5, fade: 1),
        base: Colors.black,
      ),
      child: Builder(builder: (context) {
        pane = AppBackgroundScope.paneColor(context, Colors.red);
        list = AppBackgroundScope.panelColor(context, Colors.red);
        return const SizedBox();
      }),
    ));
    expect((pane, list), (Colors.red, Colors.red));
  });
}
