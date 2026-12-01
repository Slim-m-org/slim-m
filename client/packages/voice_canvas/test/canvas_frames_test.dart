// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Frames (decision 0145) in the document: they paint below, are grabbed by their title strip and
/// border, and the membership walks answer who sits where.
library;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

CanvasStrokeInput _frame(
  String id,
  Rect box, {
  String? inFrame,
  int z = 1,
  String title = '',
}) =>
    CanvasStrokeInput(
      id: id,
      seq: z,
      zIndex: z,
      x: box.left,
      y: box.top,
      w: box.width,
      h: box.height,
      points: const [],
      width: 0,
      colorKey: '',
      kind: CanvasObjectKind.frame,
      text: title,
      frameId: inFrame,
    );

CanvasStrokeInput _note(String id, Rect box, {String? inFrame, int z = 5}) =>
    CanvasStrokeInput(
      id: id,
      seq: z,
      zIndex: z,
      x: box.left,
      y: box.top,
      w: box.width,
      h: box.height,
      points: const [],
      width: 0,
      colorKey: 'note',
      kind: CanvasObjectKind.note,
      text: id,
      frameId: inFrame,
    );

CanvasDocument _board(List<CanvasStrokeInput> inputs) {
  final document = CanvasDocument()..setViewport(const Size(1200, 800));
  for (final input in inputs) {
    document.applyPlaced(input);
  }
  return document..refresh();
}

List<String> _paintIds(CanvasDocument document) => [
      for (final slot in document.paintOrder) document.strokeAt(slot).id,
    ];

void main() {
  test('a frame paints below a note even when its z index is higher', () {
    final document = _board([
      _note('n', const Rect.fromLTWH(20, 20, 100, 60), z: 1),
      _frame('f', const Rect.fromLTWH(0, 0, 400, 300), z: 99),
    ]);
    expect(_paintIds(document), ['f', 'n']);
  });

  test('an inner frame paints above the frame around it whatever their z', () {
    final document = _board([
      _frame('inner', const Rect.fromLTWH(10, 10, 100, 100),
          inFrame: 'outer', z: 1),
      _frame('outer', const Rect.fromLTWH(0, 0, 400, 300), z: 9),
    ]);
    expect(_paintIds(document), ['outer', 'inner']);
  });

  test('nesting a frame later reorders it above its new outer frame', () {
    final document = _board([
      _frame('a', const Rect.fromLTWH(0, 0, 400, 300), z: 5),
      _frame('b', const Rect.fromLTWH(10, 10, 100, 100), z: 9),
    ]);
    expect(_paintIds(document), ['a', 'b']);
    document
      ..setFrameOf('a', 'b')
      ..refresh();
    expect(_paintIds(document), ['b', 'a']);
  });

  test('a frame is grabbed by its title strip and its border, not its body',
      () {
    final document = _board([_frame('f', const Rect.fromLTWH(0, 0, 400, 300))]);
    expect(hitTestTopmost(document, const Offset(200, 10)), 'f');
    expect(hitTestTopmost(document, const Offset(2, 150)), 'f');
    expect(hitTestTopmost(document, const Offset(200, 150)), isNull);
  });

  test('a note over a frame wins the press, and the frame answers around it',
      () {
    final document = _board([
      _frame('f', const Rect.fromLTWH(0, 0, 400, 300)),
      _note('n', const Rect.fromLTWH(10, 5, 100, 60), inFrame: 'f'),
    ]);
    expect(hitTestTopmost(document, const Offset(50, 20)), 'n');
    expect(hitTestTopmost(document, const Offset(300, 10)), 'f');
  });

  test('membership counts only while the frame is live', () {
    final document = _board([
      _frame('f', const Rect.fromLTWH(0, 0, 400, 300)),
      _note('n', const Rect.fromLTWH(10, 40, 100, 60), inFrame: 'f'),
    ]);
    expect(document.frameOf('n'), 'f');
    document.removeObject('f');
    expect(document.frameOf('n'), isNull);
  });

  test('descendants walk every level and never the frame itself', () {
    final document = _board([
      _frame('outer', const Rect.fromLTWH(0, 0, 800, 600)),
      _frame('inner', const Rect.fromLTWH(10, 40, 400, 300), inFrame: 'outer'),
      _note('a', const Rect.fromLTWH(20, 80, 100, 60), inFrame: 'inner'),
      _note('b', const Rect.fromLTWH(500, 80, 100, 60), inFrame: 'outer'),
      _note('free', const Rect.fromLTWH(900, 80, 100, 60)),
    ]);
    final frames = CanvasFrames(document);
    expect(frames.descendantsOf(['outer']), {'inner', 'a', 'b'});
    expect(frames.descendantsOf(['inner']), {'a'});
    expect(frames.ancestorsOf('a'), ['inner', 'outer']);
  });

  test('a drop lands in the innermost frame holding its centre', () {
    final document = _board([
      _frame('outer', const Rect.fromLTWH(0, 0, 800, 600)),
      _frame('inner', const Rect.fromLTWH(10, 40, 400, 300), inFrame: 'outer'),
      _note('n', const Rect.fromLTWH(900, 700, 100, 60)),
    ]);
    final frames = CanvasFrames(document);
    const inInner = Rect.fromLTWH(100, 100, 100, 60);
    const inOuterOnly = Rect.fromLTWH(500, 400, 100, 60);
    expect(frames.dropTarget('n', inInner), 'inner');
    expect(frames.dropTarget('n', inOuterOnly), 'outer');
    expect(
        frames.dropTarget('n', const Rect.fromLTWH(1000, 700, 50, 50)), isNull);
  });

  test('a frame cannot be dropped into itself or what it holds', () {
    final document = _board([
      _frame('outer', const Rect.fromLTWH(0, 0, 800, 600)),
      _frame('inner', const Rect.fromLTWH(10, 40, 400, 300), inFrame: 'outer'),
    ]);
    final frames = CanvasFrames(document);
    expect(frames.canHold('outer', 'outer'), isFalse);
    expect(frames.canHold('inner', 'outer'), isFalse);
    expect(frames.dropTarget('outer', const Rect.fromLTWH(100, 100, 100, 60)),
        isNull);
  });

  test('a chain past eight frames refuses one more, and a held subtree counts',
      () {
    final inputs = <CanvasStrokeInput>[];
    for (var level = 0; level < maxFrameDepth; level++) {
      inputs.add(
        _frame(
          'f$level',
          Rect.fromLTWH(0, 0, 800 - level * 10.0, 600 - level * 10.0),
          inFrame: level == 0 ? null : 'f${level - 1}',
        ),
      );
    }
    inputs
      ..add(_note('n', const Rect.fromLTWH(900, 0, 50, 50)))
      ..add(_frame('lone', const Rect.fromLTWH(900, 100, 50, 50)))
      ..add(_frame('pair', const Rect.fromLTWH(900, 200, 50, 50)))
      ..add(_frame('kid', const Rect.fromLTWH(905, 205, 20, 20),
          inFrame: 'pair'));
    final frames = CanvasFrames(_board(inputs));
    expect(frames.canHold('f7', 'n'), isTrue,
        reason: 'a note is not a frame level');
    expect(frames.canHold('f7', 'lone'), isFalse, reason: 'a ninth frame');
    expect(frames.canHold('f6', 'lone'), isTrue);
    expect(frames.canHold('f6', 'pair'), isFalse, reason: 'pair holds a frame');
    expect(frames.canHold('f5', 'pair'), isTrue);
  });

  test('a frame holds at most one batch worth of objects', () {
    final inputs = <CanvasStrokeInput>[
      _frame('f', const Rect.fromLTWH(0, 0, 3000, 2000)),
      for (var i = 0; i < maxFrameSubtree; i++)
        _note('m$i', Rect.fromLTWH(i * 10.0, 100, 8, 8), inFrame: 'f'),
      _note('extra', const Rect.fromLTWH(10, 10, 8, 8)),
    ];
    final frames = CanvasFrames(_board(inputs));
    expect(frames.canHold('f', 'extra'), isFalse);
    expect(frames.canHold('f', 'm0'), isTrue, reason: 'already inside');
  });

  test(
      'the title strip stays readable when zoomed out and scales when zoomed in',
      () {
    for (final zoom in [0.25, 0.5, 1.0]) {
      final world = frameTitleWorldSize(zoom);
      expect(world * zoom, greaterThanOrEqualTo(12), reason: 'zoom $zoom');
      expect(world * zoom, lessThan(40), reason: 'zoom $zoom');
    }
    expect(frameTitleWorldSize(4), 16,
        reason: 'zoomed in it is plain 16 world');
    expect(frameTitleBandHeight(40, 1), 20,
        reason: 'never past half the frame');
  });
}
