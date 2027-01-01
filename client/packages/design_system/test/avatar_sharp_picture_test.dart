// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture avatar is drawn at exactly the pixels it covers, one to one, so
/// no filter softens it, and its edge is still smooth.
///
/// Golden pictures do not cover this: the resample needs real async work, so
/// under fake time they still show the baked shape.
library;

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_design_system/src/components/core/avatar_resample.dart';

class _Picture extends ImageProvider<_Picture> {
  const _Picture(this.image);

  final ui.Image image;

  @override
  Future<_Picture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Picture key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: image.clone())),
      );
}

class _Drawn implements Canvas {
  Rect? source;
  Rect? target;
  FilterQuality? quality;

  @override
  void drawImageRect(ui.Image image, Rect src, Rect dst, Paint paint) {
    source = src;
    target = dst;
    quality = paint.filterQuality;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Widget _avatar(ImageProvider picture, {Widget Function(Widget)? around}) {
  final avatar = AppShapedImage(
    image: picture,
    size: 40,
    radius: 20,
    errorBuilder: (_) => const SizedBox.shrink(),
  );
  return MaterialApp(
    theme: buildTheme(Brightness.light, AppTokens.light),
    home: Align(
      alignment: Alignment.topLeft,
      child: around == null ? avatar : around(avatar),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
  }
}

_Drawn _draw(WidgetTester tester) {
  final box = tester.renderObject<RenderCustomPaint>(
    find.byWidgetPredicate((w) => w is CustomPaint && w.painter != null),
  );
  final drawn = _Drawn();
  box.painter!.paint(drawn, box.size);
  return drawn;
}

Future<ui.Image> _source(WidgetTester tester) async {
  final image = (await tester.runAsync(
    () => createTestImage(width: 256, height: 256),
  ))!;
  addTearDown(image.dispose);
  addTearDown(PaintingBinding.instance.imageCache.clear);
  return image;
}

/// Frames pushed by hand through one completer, as an animation's are.
class _Frames extends ImageStreamCompleter {
  void push(ui.Image image) => setImage(ImageInfo(image: image.clone()));
}

class _Moving extends ImageProvider<_Moving> {
  _Moving(this.frames);

  final _Frames frames;

  @override
  Future<_Moving> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Moving key, ImageDecoderCallback decode) =>
      frames;
}

void main() {
  for (final ratio in [1.0, 1.25, 1.5, 2.0, 3.0]) {
    testWidgets('at ${ratio}x one picture pixel is one screen pixel', (
      tester,
    ) async {
      tester.view.devicePixelRatio = ratio;
      addTearDown(tester.view.reset);
      final source = await _source(tester);
      await tester.pumpWidget(_avatar(_Picture(source)));
      await _settle(tester);
      final drawn = _draw(tester);
      expect(drawn.source!.width, (40 * ratio).roundToDouble());
      expect(drawn.target!.width * ratio, closeTo(drawn.source!.width, 1e-6));
      expect(drawn.quality, FilterQuality.none);
    });
  }

  testWidgets('between two pixels it is still drawn one to one',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final source = await _source(tester);
    await tester.pumpWidget(
      _avatar(
        _Picture(source),
        around: (child) => Padding(
          padding: const EdgeInsets.only(left: 0.5, top: 0.5),
          child: child,
        ),
      ),
    );
    await _settle(tester);
    final drawn = _draw(tester);
    expect(drawn.source!.width, 40);
    expect(drawn.quality, FilterQuality.none);
  });

  testWidgets('scaled by something above it is filtered', (tester) async {
    final source = await _source(tester);
    await tester.pumpWidget(
      _avatar(
        _Picture(source),
        around: (child) => SizedBox.square(
          dimension: 25,
          child: FittedBox(fit: BoxFit.scaleDown, child: child),
        ),
      ),
    );
    await _settle(tester);
    expect(_draw(tester).quality, FilterQuality.medium);
  });

  testWidgets('a moving picture scrolled back shows no old frame', (
    tester,
  ) async {
    final source = await _source(tester);
    final frames = _Frames();
    final alive = frames.keepAlive();
    addTearDown(alive.dispose);
    final picture = _Moving(frames);
    frames.push(source);
    await tester.pumpWidget(_avatar(picture));
    await _settle(tester);
    expect(_draw(tester).quality, FilterQuality.none, reason: 'one frame yet');
    frames.push(source);
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_avatar(picture));
    await _settle(tester);
    expect(_draw(tester).quality, isNot(FilterQuality.none));
  });

  test('the edge is blended, the middle is the picture, the corner is clear',
      () {
    final white = Uint8List(64 * 64 * 4)..fillRange(0, 64 * 64 * 4, 255);
    final out = shapedPixels(
      white,
      width: 64,
      height: 64,
      edge: 16,
      radiusFraction: 0.5,
    );
    int alpha(int x, int y) => out[(y * 16 + x) * 4 + 3];
    expect(alpha(0, 0), 0);
    expect(alpha(8, 8), 255);
    expect(alpha(2, 2), inExclusiveRange(0, 255));
    for (var i = 0; i < out.length; i += 4) {
      expect(out[i], lessThanOrEqualTo(out[i + 3]));
    }
  });

  test('a wide picture is cut to its middle', () {
    final source = Uint8List(32 * 16 * 4);
    for (var y = 0; y < 16; y++) {
      for (var x = 0; x < 32; x++) {
        final middle = x >= 8 && x < 24;
        source.setAll((y * 32 + x) * 4, [if (middle) 255 else 0, 0, 0, 255]);
      }
    }
    final out = shapedPixels(
      source,
      width: 32,
      height: 16,
      edge: 16,
      radiusFraction: 0,
    );
    expect(out[(8 * 16 + 1) * 4], 255);
    expect(out[(8 * 16 + 14) * 4], 255);
  });
}
