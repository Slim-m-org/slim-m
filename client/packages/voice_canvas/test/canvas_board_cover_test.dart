// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

CanvasDocument _document(Size viewport, {double inset = 0}) => CanvasDocument()
  ..setBoard(canvasBoard, sharedArea: canvasSharedArea)
  ..setViewport(viewport)
  ..setBottomInset(inset);

void _expectInsideBoard(CanvasDocument document, {double inset = 0}) {
  final camera = document.camera;
  final view = Rect.fromLTWH(
    camera.x,
    camera.y,
    document.viewport.width / camera.zoom,
    (document.viewport.height - inset) / camera.zoom,
  );
  final letterboxed = view.width > canvasBoard.width + 1e-6 ||
      view.height > canvasBoard.height + 1e-6;
  if (letterboxed) {
    expect(view.inflate(1e-6).overlaps(canvasBoard), isTrue);
    return;
  }
  expect(canvasBoard.inflate(1e-6).contains(view.topLeft), isTrue);
  expect(canvasBoard.inflate(1e-6).contains(view.bottomRight), isTrue);
}

double _expectedFloor(Size pane) => pane.height > pane.width
    ? boardFitZoom(canvasBoard, pane)
    : boardCoverZoom(canvasBoard, pane);

void main() {
  const panes = [Size(1200, 900), Size(390, 844), Size(2560, 1000)];

  test('the cover zoom is the larger fit ratio', () {
    expect(boardCoverZoom(canvasBoard, const Size(1200, 900)),
        closeTo(900 / 2160, 1e-9));
    expect(boardCoverZoom(canvasBoard, const Size(1920, 1080)),
        closeTo(0.5, 1e-9));
  });

  test('zooming out to the floor never shows past the board edge', () {
    for (final pane in panes) {
      final document = _document(pane);
      document.setCamera(const Camera(zoom: 0.01));
      expect(document.camera.zoom, closeTo(document.zoomFloor, 1e-9));
      expect(document.zoomFloor, closeTo(_expectedFloor(pane), 1e-9));
      _expectInsideBoard(document);
    }
  });

  test('panning at the floor stays on the board', () {
    for (final pane in panes) {
      final document = _document(pane);
      document.setCamera(const Camera(x: -5000, y: -5000, zoom: 0.01));
      _expectInsideBoard(document);
      document.setCamera(const Camera(x: 9000, y: 9000, zoom: 0.01));
      _expectInsideBoard(document);
    }
  });

  test('the dock inset keeps the view above the dock on the board', () {
    const pane = Size(1200, 900);
    final document = _document(pane, inset: 180);
    document.setCamera(const Camera(x: 9000, y: 9000, zoom: 0.01));
    _expectInsideBoard(document, inset: 180);
    document.setCamera(const Camera(x: -9000, y: -9000, zoom: 0.01));
    _expectInsideBoard(document, inset: 180);
  });

  test('fit and recenter still reach the shared area', () {
    for (final pane in panes) {
      final document = _document(pane);
      final opening = document.camera;
      document.setCamera(const Camera(x: 700, y: 400, zoom: 2));
      document.fitBoard();
      expect(document.camera, opening);
      expect(document.isFitted, isTrue);
    }
  });

  test('a follower view larger than the floor is held at the floor', () {
    const pane = Size(1200, 900);
    final camera = cameraForBoardView(canvasBoard, canvasBoard, pane);
    expect(camera.zoom, closeTo(boardCoverZoom(canvasBoard, pane), 1e-9));
  });

  test('a small rect still zooms in to fit, as a focused tile does', () {
    final document = _document(const Size(1200, 900));
    const tile = Rect.fromLTWH(100, 100, 320, 180);
    document.showWorldRect(tile);
    expect(document.camera.zoom, closeTo(1200 / 320, 1e-9));
    expect(document.worldView.contains(tile.center), isTrue);
  });

  test('a phone can zoom out until the whole board is in view', () {
    const pane = Size(390, 844);
    final document = _document(pane);
    document.setCamera(const Camera(zoom: 0.01));
    final view = document.worldView;
    expect(view.width, greaterThanOrEqualTo(canvasBoard.width - 1e-6));
    expect(view.height, greaterThanOrEqualTo(canvasBoard.height - 1e-6));
    expect(view.inflate(1e-6).contains(canvasBoard.topLeft), isTrue);
    expect(view.inflate(1e-6).contains(canvasBoard.bottomRight), isTrue);
    expect(document.camera.zoom, closeTo(390 / canvasBoard.width, 1e-9));
  });

  test('a tall pane still reads its shared fit as 100 percent', () {
    final document = _document(const Size(390, 844));
    document.fitBoard();
    expect(document.isFitted, isTrue);
    expect(document.sharedFitZoom, closeTo(390 / canvasSharedArea.width, 1e-9));
    expect(document.camera.zoom, closeTo(document.sharedFitZoom, 1e-9));
  });
}
