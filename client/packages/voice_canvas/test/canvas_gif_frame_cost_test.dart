// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What one frame of a playing picture costs a board whose ink is cached.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/src/canvas_document.dart';
import 'package:slimm_voice_canvas/src/canvas_painters.dart';

import 'support/canvas_painter_fixtures.dart';
import 'support/ink_texture_pixels.dart';

const _size = Size(1000, 1000);
const _frames = 10;

CanvasStrokeInput _line(int i) => CanvasStrokeInput(
      id: 's$i',
      seq: i + 2,
      zIndex: i + 2,
      x: (i % 20) * 48.0,
      y: (i ~/ 20) * 48.0,
      w: 16,
      h: 16,
      points: Float32List.fromList(<double>[0, 0, 16, 16]),
      width: 2,
      colorKey: 'ink',
    );

ui.Image _solid(int argb) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Color(argb), BlendMode.src);
  return recorder.endRecording().toImageSync(8, 8);
}

void main() {
  testWidgets('a new frame redraws only what its box holds', (tester) async {
    final document = CanvasDocument()..setViewport(_size);
    document.applyPlaced(
      const CanvasStrokeInput(
        id: 'gif',
        seq: 1,
        zIndex: 1,
        x: 100,
        y: 100,
        w: 100,
        h: 100,
        points: [],
        width: 0,
        colorKey: '',
        kind: CanvasObjectKind.image,
        attachmentId: 'att',
      ),
    );
    for (var i = 0; i < 400; i++) {
      document.applyPlaced(_line(i));
    }
    final still = (await tester.runAsync(
      () => createTestImage(width: 8, height: 8),
    ))!;
    addTearDown(still.dispose);
    document
      ..setImageBitmap('gif', still.clone())
      ..setCamera(const Camera())
      ..refresh();
    final painter = StrokePainter(document: document, ink: ink)
      ..devicePixelRatio = 1;
    addTearDown(() {
      painter.dispose();
      document.dispose();
    });
    void paint() => painter.paint(RecordingCanvas(), _size);
    paint();
    paint();
    expect(painter.debugHasInkTexture, isTrue);

    var listened = 0;
    document.addListener(() => listened++);
    final painted = painter.debugObjectsPainted;
    final rasterised = painter.debugTexturesRasterised;
    for (var i = 0; i < _frames; i++) {
      document.setImageFrame('gif', still.clone());
      paint();
    }
    final perFrame = (painter.debugObjectsPainted - painted) / _frames;
    final textures = painter.debugTexturesRasterised - rasterised;
    // ignore: avoid_print
    print('per frame: $perFrame objects drawn, ${textures / _frames} textures, '
        '${listened / _frames} listener rounds');

    expect(textures, 0);
    expect(listened, 0);
    // The picture and the few lines crossing its box, of 401 objects.
    expect(perFrame, lessThan(20));
    // The settle timer the first live frame armed.
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('ink over a playing picture stays over it, on the newest frame', (
    tester,
  ) async {
    final document = CanvasDocument()..setViewport(inkTestSize);
    document
      ..applyPlaced(
        const CanvasStrokeInput(
          id: 'gif',
          seq: 1,
          zIndex: 1,
          x: 100,
          y: 100,
          w: 200,
          h: 200,
          points: [],
          width: 0,
          colorKey: '',
          kind: CanvasObjectKind.image,
          attachmentId: 'att',
        ),
      )
      ..applyPlaced(
        CanvasStrokeInput(
          id: 'over',
          seq: 2,
          zIndex: 2,
          x: 50,
          y: 50,
          w: 400,
          h: 400,
          points: Float32List.fromList(<double>[0, 0, 400, 400]),
          width: 12,
          colorKey: 'ink',
        ),
      )
      ..setCamera(const Camera(x: 3.3, y: 7.7))
      ..refresh();
    final frames = [_solid(0xFF0000FF), _solid(0xFF00FF00)];
    document.setImageBitmap('gif', frames[0]);
    final painter = StrokePainter(document: document, ink: ink);
    addTearDown(() {
      painter.dispose();
      document.dispose();
    });
    await warmInkTexture(tester, painter, dpr: 1.25);

    document.setImageFrame('gif', frames[1]);
    await expectInkMatchesLive(tester, painter, document, stray: 0.001);

    document.endImageFrames('gif');
    await expectInkMatchesLive(tester, painter, document, stray: 0.001);
    await tester.pump(const Duration(seconds: 1));
  });
}
