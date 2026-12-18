// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A note placed with the Note tool takes the first typing, never moves the camera, and is saved at the size its draft showed.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_pane_harness.dart';

void main() {
  testWidgets(
    'a small dragged draft is focused and the view magnifies at most 2x',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fixture = CanvasPaneFixture();
      final container = fixture.container();
      addTearDown(container.dispose);
      addTearDown(fixture.events.close);
      await pumpCanvasPane(tester, container, tool: 'Pen');
      await pumpFrames(tester);
      final before = surfaceDocument(tester).camera;

      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pump();
      final gesture = await tester.startGesture(
        screenFor(tester, const Offset(300, 200)),
        kind: PointerDeviceKind.touch,
      );
      await gesture.moveBy(const Offset(60, 40));
      await gesture.up();
      await tester.pump();
      await tester.pump();

      final field = tester.widget<EditableText>(
        find.byWidgetPredicate((w) => w is EditableText),
      );
      expect(field.focusNode.hasFocus, isTrue);
      await pumpFrames(tester, frames: 30);
      final after = surfaceDocument(tester).camera;
      expect(field.focusNode.hasFocus, isTrue);
      expect(after.zoom, lessThanOrEqualTo(before.zoom * 2));

      await tester.enterText(
        find.byWidgetPredicate((w) => w is EditableText),
        'phone note',
      );
      await tester.pump();
      expect(field.controller.text, 'phone note');
    },
  );

  testWidgets(
    'a small dragged note opened far out leaves the camera where it was',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fixture = CanvasPaneFixture();
      final container = fixture.container();
      addTearDown(container.dispose);
      addTearDown(fixture.events.close);
      await pumpCanvasPane(tester, container, tool: 'Pen');
      await pumpFrames(tester);
      surfaceDocument(tester).setCamera(const Camera(zoom: 0.25));
      await tester.pump();
      final before = surfaceDocument(tester).camera;

      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pump();
      final gesture = await tester.startGesture(
        screenFor(tester, const Offset(300, 200)),
        kind: PointerDeviceKind.touch,
      );
      await gesture.moveBy(const Offset(60, 40));
      await gesture.up();
      await pumpFrames(tester, frames: 30);

      expect(surfaceDocument(tester).camera, before);
    },
  );

  testWidgets('a tapped note keeps the camera and saves the draft\'s size', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container, tool: 'Pen');
    await pumpFrames(tester);
    surfaceDocument(tester).setCamera(const Camera(zoom: 1.25));
    await tester.pump();
    final before = surfaceDocument(tester).camera;

    await tester.tap(find.bySemanticsLabel('Note'));
    await tester.pump();
    final tap = await tester.startGesture(
      screenFor(tester, const Offset(300, 200)),
      kind: PointerDeviceKind.mouse,
    );
    await tap.up();
    await pumpFrames(tester, frames: 30);

    final document = surfaceDocument(tester);
    final draftId = document.selectedObjectId.value!;
    final draft = document.objectBounds(draftId)!;
    expect(document.camera, before);
    final field = tester.widget<EditableText>(
      find.byWidgetPredicate((w) => w is EditableText),
    );
    expect(field.style.fontSize, greaterThanOrEqualTo(AppText.body.fontSize!));
    await tester.enterText(
      find.byWidgetPredicate((w) => w is EditableText),
      'hi',
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpFrames(tester);

    expect(document.camera, before);
    expect(fixture.posted.single['w'], closeTo(draft.w, 0.01));
    expect(fixture.posted.single['h'], closeTo(draft.h, 0.01));
  });
}
