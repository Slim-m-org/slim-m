// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a frame covers and what stays visible on it, read off the surface's own pixels.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

const _ink = Color(0xFFFF0000);
const _board = Key('board');

Future<CanvasDocument> _pump(WidgetTester tester) async {
  final document = CanvasDocument();
  addTearDown(document.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: RepaintBoundary(
        key: _board,
        child: CanvasSurface(
          document: document,
          ink: _ink,
          edgeInk: _ink,
          onStroke: (_) {},
        ),
      ),
    ),
  );
  await tester.pump();
  return document;
}

Future<Uint8List> _pixels(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  final boundary =
      tester.renderObject<RenderRepaintBoundary>(find.byKey(_board));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return bytes!.buffer.asUint8List();
  }))!;
}

CanvasStrokeInput _frame({double? opacity}) => CanvasStrokeInput(
      id: 'f',
      seq: 1,
      zIndex: 1,
      x: 20,
      y: 20,
      w: 500,
      h: 300,
      points: const [],
      width: 0,
      colorKey: '',
      kind: CanvasObjectKind.frame,
      text: 'Sprint plan',
      noteStyle: CanvasNoteStyle(fillOpacity: opacity),
    );

void main() {
  testWidgets('a connection over a frame with a solid fill is still seen', (
    tester,
  ) async {
    final document = await _pump(tester);
    document
      ..applyPlaced(_frame(opacity: 1))
      ..refresh();
    document.edges.applyPlaced(
      const CanvasEdgeInput(
        id: 'e',
        seq: 2,
        zIndex: 2,
        authorId: 'u1',
        spec: CanvasEdgeSpec(
          from: FreeEnd(Offset(100, 200)),
          to: FreeEnd(Offset(400, 200)),
        ),
        hull: Rect.fromLTWH(100, 200, 300, 0),
      ),
    );

    final bytes = await _pixels(tester);
    final width = tester.getSize(find.byKey(_board)).width.toInt();
    int at(int x, int y, int channel) => bytes[(y * width + x) * 4 + channel];

    expect([at(250, 200, 0), at(250, 200, 1), at(250, 200, 2)], [255, 0, 0]);
  });

  testWidgets('a title is back once a rename ends, even after a zoom', (
    tester,
  ) async {
    final document = await _pump(tester);
    document
      ..applyPlaced(_frame())
      ..refresh();
    await _pixels(tester);

    document.frameTitleEdit.value = 'f';
    document.setCamera(const Camera(zoom: 1.5));
    // Long enough for the ink texture to be rebuilt at the new zoom.
    await tester.pump(const Duration(seconds: 1));
    await _pixels(tester);
    await tester.pump(const Duration(seconds: 1));
    document.frameTitleEdit.value = null;
    final after = await _pixels(tester);

    document.refresh();
    final fresh = await _pump(tester);
    fresh
      ..applyPlaced(_frame())
      ..setCamera(const Camera(zoom: 1.5))
      ..refresh();
    final expected = await _pixels(tester);

    expect(after, expected);
    // The title's own band: a border and a wash alone leave it one colour across.
    final width = tester.getSize(find.byKey(_board)).width.toInt();
    final band = {
      for (var y = 36; y < 56; y++)
        for (var x = 36; x < 240; x++)
          (after[(y * width + x) * 4] << 16) |
              (after[(y * width + x) * 4 + 1] << 8) |
              after[(y * width + x) * 4 + 2],
    };
    expect(band.length, greaterThan(2), reason: 'no title was drawn');
  });
}
