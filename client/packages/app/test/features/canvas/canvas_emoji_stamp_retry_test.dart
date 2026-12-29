// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A stamp on the board whose picture could not be had at first.
library;

import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_emoji_hydrator.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

Future<ui.Image> _blank() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 4, 4), ui.Paint());
  return recorder.endRecording().toImage(4, 4);
}

const _stamp = CanvasStrokeInput(
  id: 's',
  seq: 1,
  zIndex: 1,
  x: 10,
  y: 10,
  w: 64,
  h: 64,
  points: [],
  width: 0,
  colorKey: 'ink',
  kind: CanvasObjectKind.emoji,
  text: '0190f1c2-7a3b-7c3e-8f00-1234567890ab',
);

/// Moves over the board for a while with a stamp whose picture fails [failures] times, for a
/// while (the bake throws) or for good (it answers null).
Future<bool> _showsAfter(
  WidgetTester tester, {
  required int failures,
  bool forGood = false,
}) async {
  final document = CanvasDocument()..setViewport(const Size(400, 400));
  addTearDown(document.dispose);
  document
    ..applyPlaced(_stamp)
    ..refresh();
  var left = failures;
  final hydrator = CanvasEmojiHydrator(
    document: document,
    bake: (_) async {
      if (left-- <= 0) return _blank();
      if (forGood) return null;
      throw StateError('not now');
    },
  );
  addTearDown(hydrator.dispose);
  await tester.runAsync(() async {
    for (var i = 0; i < 20; i++) {
      hydrator.hydrateVisible();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  return document.strokeIfAlive(document.paintOrder.single)!.image != null;
}

void main() {
  testWidgets('control: a stamp gets its picture', (tester) async {
    expect(await _showsAfter(tester, failures: 0), isTrue);
  });

  testWidgets('a stamp whose picture failed once gets it later', (
    tester,
  ) async {
    expect(await _showsAfter(tester, failures: 1), isTrue);
  });

  testWidgets('a stamp that cannot be had stays a placeholder', (tester) async {
    expect(await _showsAfter(tester, failures: 1, forGood: true), isFalse);
  });

  testWidgets('a still board asks again by itself', (tester) async {
    final document = CanvasDocument()..setViewport(const Size(400, 400));
    addTearDown(document.dispose);
    document
      ..applyPlaced(_stamp)
      ..refresh();
    var asked = 0;
    final hydrator = CanvasEmojiHydrator(
      document: document,
      bake: (_) async {
        asked++;
        throw StateError('not now');
      },
    );
    hydrator.hydrateVisible();
    await tester.pump();
    expect(asked, 1);
    await tester.pump(canvasEmojiRetry.delay(0));
    expect(asked, 2);
    // Disposed here, with the next try still waiting.
    hydrator.dispose();
  });
}
