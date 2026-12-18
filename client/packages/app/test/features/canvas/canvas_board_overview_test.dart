// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The board overview: shown on a wide pane only, and a tap on it pans the
/// view there. Also the view-relative note size on a phone's full-board view.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_board_overview.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_quick_placement.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

CanvasDocument _document(Size pane) => CanvasDocument()
  ..setBoard(
    canvasBoard,
    sharedArea: canvasSharedArea,
    openingView: canvasOpeningView(canvasSharedArea),
  )
  ..setViewport(pane);

Future<void> _pump(
  WidgetTester tester,
  CanvasDocument document,
  double width,
) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: Scaffold(
        body: Stack(
          children: [
            CanvasBoardOverview(document: document, tokens: AppTokens.dark),
          ],
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('a wide pane shows the overview at its fixed size', (
    tester,
  ) async {
    await _pump(tester, _document(const Size(1280, 720)), 1280);
    final size = tester.getSize(find.byKey(canvasBoardOverviewKey));
    expect(size, canvasOverviewSize);
  });

  testWidgets('a phone width pane has no overview', (tester) async {
    await _pump(tester, _document(const Size(390, 844)), 390);
    expect(find.byKey(canvasBoardOverviewKey), findsNothing);
  });

  testWidgets('the cut-over is the compact width', (tester) async {
    final document = _document(const Size(600, 700));
    await _pump(tester, document, kCompactWidth - 1);
    expect(find.byKey(canvasBoardOverviewKey), findsNothing);
    await _pump(tester, document, kCompactWidth);
    await tester.pump();
    expect(find.byKey(canvasBoardOverviewKey), findsOneWidget);
  });

  testWidgets('a tap on the overview centres the view on that board point', (
    tester,
  ) async {
    final document = _document(const Size(1280, 720));
    await _pump(tester, document, 1280);
    final box = tester.getRect(find.byKey(canvasBoardOverviewKey));
    await tester.tapAt(box.topLeft + const Offset(20, 20));
    final target = canvasOverviewWorldPoint(
      const Offset(20, 20),
      canvasOverviewSize,
      canvasBoard,
    );
    final centre = document.worldView.center;
    expect(centre.dx, closeTo(target.dx, 1e-6));
    expect(centre.dy, closeTo(target.dy, 1e-6));
    expect(document.isAtOpening, isFalse);
  });

  testWidgets('a drag on the overview follows the pointer', (tester) async {
    final document = _document(const Size(1280, 720));
    await _pump(tester, document, 1280);
    final box = tester.getRect(find.byKey(canvasBoardOverviewKey));
    final before = document.worldView.center;
    await tester.dragFrom(box.center, const Offset(30, 0));
    expect(document.worldView.center.dx, greaterThan(before.dx));
  });

  test('the overview point maps the corners to the board corners', () {
    expect(
      canvasOverviewWorldPoint(Offset.zero, canvasOverviewSize, canvasBoard),
      canvasBoard.topLeft,
    );
    expect(
      canvasOverviewWorldPoint(
        canvasOverviewSize.bottomRight(Offset.zero),
        canvasOverviewSize,
        canvasBoard,
      ),
      canvasBoard.bottomRight,
    );
  });

  test('a default note on a phone stays small at the whole-board view', () {
    const pane = Size(390, 844);
    final floor = boardZoomFloor(canvasBoard, pane);
    final onScreen = defaultNoteWidth * defaultBoxScale(floor) * floor;
    expect(onScreen, inInclusiveRange(30, 60));
    final opening = _document(pane).camera.zoom;
    final atOpening = defaultNoteWidth * defaultBoxScale(opening) * opening;
    expect(atOpening, lessThanOrEqualTo(170 + 1e-6));
  });
}
