// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A jumped-to message stands in the middle of the list and stays there while
/// the rows around it change, until the reader scrolls.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';

import '../../message_transcript_extent_harness.dart';

Message _message(int seq, {int lines = 1}) => Message(
  id: 'm$seq',
  channelId: 'c1',
  authorId: seq.isEven ? 'ann' : 'bo',
  authorDisplayName: seq.isEven ? 'Ann' : 'Bo',
  seq: seq,
  content: ['line $seq', for (var i = 1; i < lines; i++) 'more'].join('\n'),
  createdAt: 1700000000000 + seq * 1000,
  pending: false,
  failed: false,
);

List<Message> _rows({
  int from = 1,
  int to = 200,
  Map<int, int> lines = const {},
}) => [
  for (var seq = from; seq <= to; seq++) _message(seq, lines: lines[seq] ?? 1),
];

class _Rig {
  _Rig(this.tester, this.target);

  final WidgetTester tester;
  final int target;
  final controller = ScrollController();
  var lost = 0;

  Future<void> show(
    List<Message> rows, {
    int token = 1,
    bool isThread = false,
  }) async {
    await tester.pumpWidget(
      app(
        transcript(
          controller: controller,
          count: rows.length,
          rows: rows,
          jumpTargetId: 'm$target',
          jumpToken: token,
          isThread: isThread,
          onJumpLost: () => lost++,
        ),
      ),
    );
    await tester.pump();
  }

  Rect get row => tester.getRect(find.byKey(ValueKey('m$target')));

  double get fromMiddle => row.center.dy - tester.view.physicalSize.height / 2;
}

Future<_Rig> _open(WidgetTester tester, int target) async {
  sizeViewport(tester);
  final rig = _Rig(tester, target);
  addTearDown(rig.controller.dispose);
  return rig;
}

void _jumpTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(name, (tester) async {
      await body(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });

void main() {
  _jumpTest('it is in the middle in the first frame that shows it', (
    tester,
  ) async {
    final rig = await _open(tester, 60);
    await rig.show(_rows());
    expect(rig.fromMiddle.abs(), lessThan(1));
    expect(rig.controller.offset, rig.controller.offset.roundToDouble());
  });

  for (final (what, grown) in [('below', 62), ('above', 58), ('itself', 60)]) {
    _jumpTest('long after the flash, a row growing $what leaves it there', (
      tester,
    ) async {
      final rig = await _open(tester, 60);
      await rig.show(_rows());
      await tester.pump(const Duration(seconds: 20));
      await rig.show(_rows(lines: {grown: 12}));
      expect(rig.fromMiddle.abs(), lessThan(1));
    });
  }

  _jumpTest('a list that gets shorter keeps it in the middle', (tester) async {
    final rig = await _open(tester, 60);
    await rig.show(_rows());
    tester.view.physicalSize = const Size(800, 500);
    await tester.pump();
    expect(rig.fromMiddle.abs(), lessThan(1));
  });

  _jumpTest('at the oldest end the list does not open a gap', (tester) async {
    final rig = await _open(tester, 1);
    await rig.show(_rows());
    final position = rig.controller.position;
    expect(position.pixels, closeTo(position.maxScrollExtent, 0.01));
    expect(rig.row.top, greaterThanOrEqualTo(0));

    await rig.show(_rows(from: -80));
    expect(rig.fromMiddle.abs(), lessThan(1), reason: 'there is room now');
  });

  _jumpTest('at the newest end the list still follows arrivals', (
    tester,
  ) async {
    final rig = await _open(tester, 199);
    await rig.show(_rows());
    expect(rig.controller.offset, 0);
    await rig.show(_rows(to: 230));
    expect(rig.controller.offset, 0);
    expect(find.byKey(const ValueKey('m230')), findsOneWidget);
  });

  _jumpTest('a message taller than the list shows its beginning', (
    tester,
  ) async {
    final rig = await _open(tester, 60);
    await rig.show(_rows(lines: {60: 90}));
    expect(rig.row.height, greaterThan(900));
    expect(rig.row.top, closeTo(0, 1));
  });

  _jumpTest('from far up, a jump to a newer message lands as exactly', (
    tester,
  ) async {
    final rig = await _open(tester, 150);
    await tester.pumpWidget(
      app(transcript(controller: rig.controller, count: 0, rows: _rows())),
    );
    rig.controller.jumpTo(4000);
    await tester.pump();
    // Rows below have changed size since they were laid out.
    await rig.show(_rows(lines: {for (var i = 151; i <= 200; i++) i: 5}));
    expect(rig.fromMiddle.abs(), lessThan(1));
  });

  _jumpTest('the last rows are all there on the way down from it', (
    tester,
  ) async {
    final rig = await _open(tester, 150);
    await rig.show(_rows());
    for (var seq = 160; seq <= 200; seq += 5) {
      await tester.pump();
      final row = find.byKey(ValueKey('m$seq'));
      for (var i = 0; i < 40 && row.evaluate().isEmpty; i++) {
        rig.controller.jumpTo(rig.controller.offset - 20);
        await tester.pump();
      }
      expect(row, findsOneWidget);
    }
  });

  _jumpTest('a wheel notch ends the hold', (tester) async {
    final rig = await _open(tester, 60);
    await rig.show(_rows());
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byKey(const ValueKey('m60'))),
        scrollDelta: const Offset(0, -120),
      ),
    );
    await tester.pump();
    final after = rig.fromMiddle;
    expect(after, closeTo(120, 1));
    await rig.show(_rows(lines: {70: 6}));
    expect(rig.fromMiddle, closeTo(after, 1));
  });

  _jumpTest('a drag ends the hold', (tester) async {
    final rig = await _open(tester, 60);
    await rig.show(_rows());
    final finger = await tester.startGesture(const Offset(400, 450));
    for (var i = 0; i < 10; i++) {
      await finger.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final after = rig.fromMiddle;
    expect(after, greaterThan(100));
    await tester.pump(const Duration(milliseconds: 200));
    expect(rig.fromMiddle, closeTo(after, 1));
    await finger.up();
  });

  _jumpTest('a click or a key that scrolls nothing does not end it', (
    tester,
  ) async {
    final rig = await _open(tester, 60);
    await rig.show(_rows());
    await tester.tapAt(const Offset(700, 450));
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump(const Duration(milliseconds: 500));
    await rig.show(_rows(lines: {62: 12, 58: 12}));
    expect(rig.fromMiddle.abs(), lessThan(1));
  });

  _jumpTest('a second jump to the same message brings it back', (tester) async {
    final rig = await _open(tester, 60);
    await rig.show(_rows());
    rig.controller.jumpTo(rig.controller.offset + 200);
    await tester.pump();
    expect(rig.fromMiddle, closeTo(200, 1));
    await rig.show(_rows(), token: 2);
    expect(rig.fromMiddle.abs(), lessThan(1));
  });

  _jumpTest('a fling still running does not carry the list past it', (
    tester,
  ) async {
    final rig = await _open(tester, 60);
    await tester.pumpWidget(
      app(transcript(controller: rig.controller, count: 0, rows: _rows())),
    );
    await tester.flingFrom(const Offset(400, 300), const Offset(0, 300), 4000);
    await tester.pump(const Duration(milliseconds: 32));
    await rig.show(_rows());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(rig.fromMiddle.abs(), lessThan(1));
  });

  for (final (what, count) in [('short', 5), ('full', 38), ('long', 120)]) {
    _jumpTest('in a $what thread it is as near the middle as it can be', (
      tester,
    ) async {
      final rig = await _open(tester, 4);
      await rig.show(
        _rows(to: count, lines: {for (var i = 1; i <= count; i++) i: 3}),
        isThread: true,
      );
      final position = rig.controller.position;
      expect(position.outOfRange, isFalse);
      if (count == 5) {
        expect(position.maxScrollExtent, 0);
        expect(rig.row.top, greaterThanOrEqualTo(0));
      } else {
        expect(position.pixels, closeTo(position.maxScrollExtent, 0.01));
        expect(rig.row.top, inInclusiveRange(0, 450));
      }
    });
  }

  _jumpTest('a message that never turns up is said to be lost, once', (
    tester,
  ) async {
    final rig = await _open(tester, 999);
    await rig.show(_rows());
    await tester.pump(const Duration(seconds: 4));
    expect(rig.lost, 0);
    await tester.pump(const Duration(seconds: 10));
    expect(rig.lost, 1);
  });
}
