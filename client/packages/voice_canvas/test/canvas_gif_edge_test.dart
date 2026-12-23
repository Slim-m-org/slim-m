// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The border of a playing picture over the cached ink: no trace of an earlier frame at any scale.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/src/canvas_document.dart';
import 'package:slimm_voice_canvas/src/canvas_painters.dart';

import 'support/ink_texture_pixels.dart';

ui.Image _solid(int argb) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Color(argb), BlendMode.src);
  return recorder.endRecording().toImageSync(8, 8);
}

/// As far out as a texture drawn at 1 still covers the view, with the picture's right edge on a whole pixel.
const _outZoom = 0.67;
const _outX = 300 - 365 / _outZoom;

void main() {
  testWidgets('no edge keeps the old frame, at fractional places and scales', (
    tester,
  ) async {
    final left = <String>[];
    for (final dpr in [1.0, 1.25, 1.5, 2.0, 2.625]) {
      for (final zoom in [1.0, 1.19, 1.63, 1.97, 0.73]) {
        for (final pan in [0.0, 0.3, 0.55, 0.8]) {
          final document = CanvasDocument()..setViewport(inkTestSize);
          document
            ..applyPlaced(_picture('gif', 100.4))
            ..setImageBitmap('gif', _solid(0xFFFF0000))
            ..setCamera(Camera(x: pan, y: pan))
            ..refresh();
          final painter =
              StrokePainter(document: document, ink: const Color(0xFF0000FF));
          await warmInkTexture(tester, painter, dpr: dpr);

          document
            ..setImageFrame('gif', _solid(0xFF00FF00))
            ..setCamera(Camera(x: pan + pan / 3, y: pan, zoom: zoom));
          final bytes = await inkFramePixels(tester, painter);
          expect(_mostGreen(bytes), 255, reason: 'the new frame is drawn');
          final worst = _mostRed(bytes);
          if (worst > 0) left.add('dpr $dpr zoom $zoom pan $pan: $worst');
          painter.dispose();
          document.dispose();
          await tester.pump(const Duration(seconds: 1));
        }
      }
    }
    expect(left, isEmpty);
  });

  testWidgets('what lies just beside a playing picture stays, zoomed out', (
    tester,
  ) async {
    final document = CanvasDocument()..setViewport(inkTestSize);
    addTearDown(document.dispose);
    document
      ..applyPlaced(_picture('gif', 100, w: 200))
      ..applyPlaced(_picture('beside', 302.76))
      ..setImageBitmap('gif', _solid(0xFFFF0000))
      ..setImageBitmap('beside', _solid(0xFF0000FF))
      ..refresh();
    final painter =
        StrokePainter(document: document, ink: const Color(0xFF0000FF));
    addTearDown(painter.dispose);
    await warmInkTexture(tester, painter);
    document
      ..setImageFrame('gif', _solid(0xFF00FF00))
      ..setCamera(const Camera(x: _outX, y: _outX, zoom: _outZoom));
    final bytes = await inkFramePixels(tester, painter);
    // The picture ends at 365 on screen and is redrawn to 367, where the neighbour already has a sliver of its first pixel.
    final blue = bytes[(300 * inkTestSize.width.toInt() + 366) * 4 + 2];
    expect(blue, greaterThan(15));
  });
}

CanvasStrokeInput _picture(String id, double x, {double w = 199.3}) =>
    CanvasStrokeInput(
      id: id,
      seq: 1,
      zIndex: 1,
      x: x,
      y: 100.7,
      w: w,
      h: 151.9,
      points: const [],
      width: 0,
      colorKey: '',
      kind: CanvasObjectKind.image,
      attachmentId: 'att',
    );

int _mostRed(Uint8List rgba) => _most(rgba, 0);

int _mostGreen(Uint8List rgba) => _most(rgba, 1);

int _most(Uint8List rgba, int channel) {
  var most = 0;
  for (var i = channel; i < rgba.length; i += 4) {
    if (rgba[i] > most) most = rgba[i];
  }
  return most;
}
