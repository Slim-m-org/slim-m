// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The fullscreen viewer decodes a picture at the screen's size, and a still
/// again with more pixels once somebody zooms, on the web up to a texture a browser can hold.
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/providers/bounded_image_decode.dart';
import 'package:slimm_app/src/features/messages/widgets/fullscreen_image_page.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/plain_jpeg.dart';

final _gif = base64Decode(
  'R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==',
);
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
  'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

final _picture = find.byType(Image);

Future<ImageProvider> _provider(WidgetTester tester, Uint8List bytes) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: FullscreenImagePage(
          filename: 'x',
          bytes: bytes,
          onDismiss: () {},
          onZoomChanged: (_) {},
        ),
      ),
    ),
  );
  return tester.widget<Image>(_picture).image;
}

/// White, with a black line one pixel wide every ten.
Future<Uint8List> _linesPng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
  final black = Paint()..isAntiAlias = false;
  for (var x = 5; x < width; x += 10) {
    canvas.drawRect(
      Rect.fromLTWH(x.toDouble(), 0, 1, height.toDouble()),
      black,
    );
  }
  final image = await recorder.endRecording().toImage(width, height);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}

ui.Image? _shown(WidgetTester tester) =>
    tester.widget<RawImage>(find.byWidgetPredicate((w) => w is RawImage)).image;

/// The pixel size the page's image actually decoded to, once it has.
Future<Size> _decodedSize(WidgetTester tester) async {
  ui.Image? decoded;
  for (var i = 0; i < 200 && decoded == null; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    decoded = _shown(tester);
  }
  expect(decoded, isNotNull, reason: 'the image never decoded');
  return Size(decoded!.width.toDouble(), decoded.height.toDouble());
}

Future<void> _zoom(WidgetTester tester, double scale) async {
  final viewer = tester
      .element(_picture)
      .findAncestorWidgetOfExactType<InteractiveViewer>()!;
  viewer.transformationController!.value = Matrix4.diagonal3Values(
    scale,
    scale,
    1,
  );
  await tester.pump();
}

/// Waits for a picture [width] wide; the one before it stays drawn meanwhile.
Future<void> _untilDecoded(WidgetTester tester, double width) async {
  for (var i = 0; i < 200; i++) {
    final size = await _decodedSize(tester);
    if (size.width == width) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  fail('never decoded $width wide');
}

void main() {
  testWidgets(
    'an animation is decoded no wider than the step above the screen',
    (tester) async {
      final image = await _provider(tester, Uint8List.fromList(_gif));

      expect(image, isA<ResizeImage>());
      expect((image as ResizeImage).width, 1024);
    },
  );

  testWidgets('a small still keeps every pixel', (tester) async {
    await _provider(tester, Uint8List.fromList(_png));

    expect(await _decodedSize(tester), const Size(1, 1));
  });

  testWidgets('a large still is decoded for the screen, whole for a deep zoom, '
      'and for the screen again after it', (tester) async {
    await _provider(tester, plainJpeg(8192, 1024));
    expect(await _decodedSize(tester), const Size(1024, 128));
    final place = tester.getRect(_picture);

    await _zoom(tester, 3);
    await _untilDecoded(tester, 4096);
    expect(tester.getSize(_picture), place.size);

    await _zoom(tester, 12);
    await _untilDecoded(tester, 8192);
    expect(tester.getSize(_picture), place.size);

    await _zoom(tester, 1);
    await _untilDecoded(tester, 1024);
    expect(PaintingBinding.instance.imageCache.currentSizeBytes, lessThan(2e6));
  });

  testWidgets('a large png is decoded at half its size, so no line is lost, '
      'and whole for a zoom', (tester) async {
    final lines = await tester.runAsync(() => _linesPng(4000, 40));
    await _provider(tester, lines!);
    expect(await _decodedSize(tester), const Size(2000, 20));
    final pixels = await tester.runAsync(() async {
      final shown = _shown(tester)!;
      return (await shown.toByteData())!.buffer.asUint8List();
    });
    for (var line = 5; line < 4000; line += 10) {
      final at = line ~/ 2;
      final darkest = [
        for (var x = at - 1; x <= at + 1; x++) pixels![(2000 * 10 + x) * 4],
      ].reduce((a, b) => a < b ? a : b);
      expect(darkest, lessThan(200), reason: 'the line at $line');
    }

    await _zoom(tester, 3);
    await _untilDecoded(tester, 4000);
  });

  testWidgets('a window made wider step by step rarely decodes again', (
    tester,
  ) async {
    await _provider(tester, plainJpeg(6000, 3000));
    tester.view.devicePixelRatio = 1;
    final asked = <ImageProvider>{};
    for (var width = 1000; width <= 1210; width += 7) {
      tester.view.physicalSize = Size(width.toDouble(), 600);
      await tester.pump();
      asked.add(tester.widget<Image>(_picture).image);
    }
    // 1536 and 2048 pixels wide.
    expect(asked, hasLength(2));
  });

  testWidgets('a zoom that cannot be decoded keeps the picture there was', (
    tester,
  ) async {
    final bytes = plainJpeg(8192, 1024);
    await _provider(tester, bytes);
    await _decodedSize(tester);
    final failing = await SizedPicture(
      bytes,
      width: 4096,
      height: 4096,
    ).obtainKey(ImageConfiguration.empty);
    PaintingBinding.instance.imageCache.putIfAbsent(
      failing,
      () => OneFrameImageStreamCompleter(
        Future.delayed(
          const Duration(milliseconds: 1),
          () => throw StateError('no memory'),
        ),
      )..addEphemeralErrorListener((_, _) {}),
    );

    await _zoom(tester, 3);
    await tester.pump(const Duration(milliseconds: 5));
    for (var i = 0; i < 3; i++) {
      expect(find.textContaining('Could not open'), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is RawImage && w.image != null),
        findsOneWidget,
      );
      await tester.pump();
    }
    await _untilDecoded(tester, 2048);
    await _zoom(tester, 4);
    await tester.pump();
    expect((await _decodedSize(tester)).width, 2048);
  });

  test('a still is decoded for the screen and for each step of a zoom', () {
    int? edge(int zoom, {bool web = false, int? longest, int screen = 1600}) =>
        fullscreenDecodeEdge(
          screen: screen,
          animated: false,
          web: web,
          zoom: zoom,
          longest: longest,
        );
    expect(edge(1), 1600);
    expect(edge(4), 6400);
    expect(edge(4, web: true), kWebStillMaxEdge);
    expect(edge(1, web: true, screen: 5120), 5120);
    expect(edge(4, longest: 8000), 6400);
    expect(edge(8, longest: 8000), isNull);
    expect(edge(1, longest: 900), isNull);
    expect(
      fullscreenDecodeEdge(screen: 1600, animated: true, web: false, zoom: 8),
      1600,
    );
  });

  test('a png is only ever halved, or decoded whole', () {
    int? edge(int longest, {int zoom = 1, bool web = false}) =>
        fullscreenDecodeEdge(
          screen: 1536,
          animated: false,
          web: web,
          zoom: zoom,
          longest: longest,
          shrunkByDecoder: false,
        );
    expect(edge(1200), isNull);
    expect(edge(3000), isNull);
    expect(edge(3840), 1920);
    expect(edge(3840, zoom: 2), isNull);
    expect(edge(12000), 6000);
    expect(edge(12000, web: true), kWebStillMaxEdge);
  });

  test('a zoom step has a pixel for every one shown', () {
    for (final (scale, step) in [
      (1.2, 2),
      (2.0, 2),
      (2.1, 4),
      (4.0, 4),
      (5.0, 8),
    ]) {
      expect(fullscreenZoomStep(scale), step, reason: '$scale');
    }
  });
}
