// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The opening view: a quarter of the shared area, or the content's frame.
library;

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/src/canvas_painters.dart' show GridPainter;
import 'package:slimm_voice_canvas/voice_canvas.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 720);
const _outline = Color(0xFF123456);

CanvasDocument _opened(Size pane) => CanvasDocument()
  ..setBoard(
    canvasBoard,
    sharedArea: canvasSharedArea,
    openingView: canvasOpeningView(canvasSharedArea),
  )
  ..setViewport(pane);

void _addNote(CanvasDocument document, Rect box) => document.applyPlaced(
      CanvasStrokeInput(
        id: 'n${box.left}',
        seq: 1,
        zIndex: 1,
        kind: CanvasObjectKind.note,
        x: box.left,
        y: box.top,
        w: box.width,
        h: box.height,
        points: const [],
        width: 1,
        colorKey: 'ink',
      ),
    );

class _Recorder implements Canvas {
  final List<(Rect, Color)> rects = [];

  @override
  void drawRect(Rect rect, Paint paint) => rects.add((rect, paint.color));

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

bool _outlineDrawn(CanvasDocument document) {
  final recorder = _Recorder();
  GridPainter(
    document: document,
    line: const Color(0xFF000000),
    letterbox: const Color(0xFFFFFFFF),
    sharedOutline: _outline,
  ).paint(recorder, document.viewport);
  return recorder.rects.any((r) => r.$2.toARGB32() == _outline.toARGB32());
}

void main() {
  test('an empty board opens on the middle quarter of the shared area', () {
    final view = canvasOpeningView(canvasSharedArea);
    expect(view, const Rect.fromLTWH(480, 270, 960, 540));
    for (final pane in [_phone, _desktop]) {
      final document = _opened(pane);
      expect(document.isAtOpening, isTrue);
      expect(document.isFitted, isFalse);
      final shown = document.worldView;
      expect(shown.center.dx, closeTo(view.center.dx, 1e-6));
      expect(shown.center.dy, closeTo(view.center.dy, 1e-6));
      expect(shown.width, greaterThanOrEqualTo(view.width - 1e-6));
      expect(shown.height, greaterThanOrEqualTo(view.height - 1e-6));
      expect(
        document.camera.zoom / document.sharedFitZoom,
        closeTo(2, 1e-9),
      );
    }
  });

  test('a desktop opening reads 200 percent', () {
    final document = _opened(_desktop);
    expect(
      document.camera.zoom / document.sharedFitZoom,
      closeTo(2, 1e-9),
    );
  });

  test('content is framed, held between the quarter and the shared area', () {
    const small = Rect.fromLTWH(900, 480, 100, 60);
    expect(canvasOpeningView(canvasSharedArea, small).width, 960);
    const huge = Rect.fromLTWH(-800, -400, 3000, 1500);
    final wide = canvasOpeningView(canvasSharedArea, huge);
    expect(wide.width, canvasSharedArea.width);
    expect(wide.height, canvasSharedArea.height);
    const mid = Rect.fromLTWH(200, 100, 1000, 500);
    final framed = canvasOpeningView(canvasSharedArea, mid);
    expect(framed.width, inInclusiveRange(960, 1920));
    expect(framed.contains(mid.topLeft), isTrue);
    expect(framed.contains(mid.bottomRight), isTrue);
    expect(framed.width / framed.height, closeTo(16 / 9, 1e-9));
  });

  test('settling reframes an untouched view on the loaded content', () {
    final document = _opened(_desktop);
    _addNote(document, const Rect.fromLTWH(1200, 700, 300, 200));
    _addNote(document, const Rect.fromLTWH(1600, 800, 300, 200));
    document.settleOpeningView();
    final shown = document.worldView;
    expect(shown.contains(const Offset(1200, 700)), isTrue);
    expect(shown.contains(const Offset(1900, 1000)), isTrue);
    expect(document.isAtOpening, isTrue);
    expect(
      document.camera.zoom,
      greaterThanOrEqualTo(document.sharedFitZoom - 1e-9),
    );
  });

  test('settling leaves a viewer who moved where they are', () {
    final document = _opened(_desktop);
    document.setCamera(const Camera(x: 100, y: 100, zoom: 1.5));
    final moved = document.camera;
    _addNote(document, const Rect.fromLTWH(1200, 700, 300, 200));
    document.settleOpeningView();
    expect(document.isAtOpening, isFalse);
    expect(document.camera, moved);
  });

  test('coming back to the opening camera is the opening view again', () {
    final document = _opened(_desktop);
    final opening = document.camera;
    document.setCamera(const Camera(x: 100, y: 100, zoom: 1.5));
    expect(document.isAtOpening, isFalse);
    document.setCamera(opening);
    expect(document.isAtOpening, isTrue);
  });

  test('Fit still goes to the shared area from the opening view', () {
    final document = _opened(_phone);
    document.fitBoard();
    expect(document.isFitted, isTrue);
    expect(document.isAtOpening, isFalse);
    expect(document.visibleBoard, canvasSharedArea);
  });

  test('a document with no opening view still opens on the shared area', () {
    final document = CanvasDocument()
      ..setBoard(canvasBoard, sharedArea: canvasSharedArea)
      ..setViewport(_desktop);
    expect(document.isFitted, isTrue);
    expect(document.isAtOpening, isFalse);
  });

  test('the shared outline is drawn only zoomed in past 100 percent', () {
    final document = _opened(_desktop);
    expect(_outlineDrawn(document), isTrue);
    document.fitBoard();
    expect(_outlineDrawn(document), isFalse);
    document.setCamera(const Camera(x: 0, y: 0, zoom: 0.5));
    expect(_outlineDrawn(document), isFalse);
    document.setCamera(Camera(zoom: document.sharedFitZoom * 1.5));
    expect(_outlineDrawn(document), isTrue);
  });
}
