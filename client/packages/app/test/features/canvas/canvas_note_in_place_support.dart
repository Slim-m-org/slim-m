// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the in-place note tests share: a pane holding one note, clicks in world coordinates, typing and the commit keys.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_pane_harness.dart';

/// The reference note box, whose text is 18 world units tall: readable at zoom 1.
Map<String, dynamic> inPlaceNote({
  String text = 'before',
  String authorId = 'me',
  Map<String, Object?> props = const {},
}) => {
  ...canvasNoteJson('note', x: 100, authorId: authorId, text: text),
  'y': 100.0,
  'w': 330.0,
  'h': 210.0,
  'props': {'text': text, ...props},
};

const onNotePoint = Offset(300, 200);
const emptyPoint = Offset(700, 500);
final noteEditorRect = find.byKey(const ValueKey('canvas-note-editor-rect'));
final noteEditable = find.descendant(
  of: noteEditorRect,
  matching: find.byWidgetPredicate((w) => w is EditableText),
);

Future<CanvasPaneFixture> openNotePane(
  WidgetTester tester, {
  Map<String, dynamic>? note,
  int placeStatus = 201,
  int opsStatus = 201,
  String? tool,
  bool noteStyle = true,
  Size size = const Size(1280, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = CanvasPaneFixture(
    placeStatus: placeStatus,
    opsPostStatus: opsStatus,
  )..objects = [?note];
  if (!noteStyle) {
    fixture.routes = (request) async => request.url.path == '/version'
        ? jsonResponse({
            'name': 'slim-m',
            'version': '0.118.0',
            'protocol': 1,
            'push_enabled': false,
            'invite_required': false,
            'claimed': true,
          })
        : null;
  }
  final container = fixture.container();
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  await pumpCanvasPane(tester, container, tool: tool);
  await pumpFrames(tester);
  if (tool == null) {
    await tester.tap(find.bySemanticsLabel('Pan'));
    await tester.pump();
  }
  return fixture;
}

Future<void> clickWorld(WidgetTester tester, Offset world) async {
  final camera = surfaceDocument(tester).camera;
  final gesture = await tester.startGesture(
    screenFor(
      tester,
      Offset(
        (world.dx - camera.x) * camera.zoom,
        (world.dy - camera.y) * camera.zoom,
      ),
    ),
    kind: PointerDeviceKind.mouse,
  );
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> openNoteEditor(WidgetTester tester) async {
  await clickWorld(tester, onNotePoint);
  await clickWorld(tester, onNotePoint);
  await pumpFrames(tester, frames: 15);
  expect(noteEditorRect, findsOneWidget);
}

Future<void> typeNote(WidgetTester tester, String text) async {
  await tester.enterText(noteEditable, text);
  await tester.pump();
}

Future<void> commitNoteWithKeys(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await pumpFrames(tester);
}

Rect noteRectOnScreen(WidgetTester tester) {
  final document = surfaceDocument(tester);
  final bounds = document.objectBounds('note')!;
  final camera = document.camera;
  return Rect.fromLTWH(
    (bounds.x - camera.x) * camera.zoom,
    (bounds.y - camera.y) * camera.zoom,
    bounds.w * camera.zoom,
    bounds.h * camera.zoom,
  ).shift(tester.getTopLeft(find.byWidgetPredicate((w) => w is CanvasSurface)));
}
