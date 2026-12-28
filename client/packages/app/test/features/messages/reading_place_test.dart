// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The line a scrolled-up reader is on stays put whatever happens below it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';

import '../../message_transcript_extent_harness.dart';

Message _message(int seq, {String? content, String author = 'a'}) => Message(
  id: 'm$seq',
  channelId: 'c1',
  authorId: author,
  authorDisplayName: author,
  seq: seq,
  content: content ?? 'line $seq',
  createdAt: 1700000000000 + seq * 1000,
  pending: false,
  failed: false,
);

final _tall = List.filled(12, 'a new tall row').join('\n');

List<Message> _channel() => [for (var i = 1; i <= 200; i++) _message(i)];

Future<void> _show(
  WidgetTester tester,
  ScrollController controller,
  List<Message> rows,
) async {
  await tester.pumpWidget(
    app(
      transcript(
        controller: controller,
        count: rows.length,
        rows: rows,
        atLatest: controller.hasClients && controller.offset <= 4,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// The message lines on screen, by where their top sits.
Map<String, double> _onScreen(WidgetTester tester, Iterable<Message> rows) {
  final places = <String, double>{};
  for (final row in rows) {
    final line = find.text(row.content, findRichText: true);
    if (line.evaluate().length != 1) continue;
    final top = tester.getTopLeft(line).dy;
    if (top > 0 && top < 500) places[row.id] = top;
  }
  return places;
}

void main() {
  Future<void> expectHeld(
    WidgetTester tester,
    List<Message> Function(List<Message> rows) change, {
    double scrolled = 450,
  }) async {
    sizeViewport(tester);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final rows = _channel();
    await _show(tester, controller, rows);
    controller.jumpTo(scrolled);
    await tester.pump();
    final before = _onScreen(tester, rows);
    expect(before.length, greaterThan(5));

    await _show(tester, controller, change(rows));

    final after = _onScreen(tester, rows);
    for (final id in before.keys.where(after.containsKey)) {
      expect(
        after[id],
        moreOrLessEquals(before[id]!, epsilon: 0.01),
        reason: id,
      );
    }
    expect(after.length, greaterThan(5));
  }

  for (final scrolled in [120.0, 450.0, 1500.0]) {
    testWidgets('a short arrival holds the place, $scrolled up', (
      tester,
    ) async {
      await expectHeld(
        tester,
        (rows) => [...rows, _message(201, author: 'b')],
        scrolled: scrolled,
      );
    });

    testWidgets('a tall arrival holds the place, $scrolled up', (tester) async {
      await expectHeld(
        tester,
        (rows) => [...rows, _message(201, content: _tall, author: 'b')],
        scrolled: scrolled,
      );
    });

    testWidgets('many arrivals at once hold the place, $scrolled up', (
      tester,
    ) async {
      await expectHeld(
        tester,
        (rows) => [...rows, for (var i = 201; i <= 240; i++) _message(i)],
        scrolled: scrolled,
      );
    });
  }

  testWidgets('a row growing below holds the place', (tester) async {
    await expectHeld(
      tester,
      (rows) => [
        for (final row in rows)
          row.seq == 199 ? _message(199, content: _tall) : row,
      ],
      scrolled: 120,
    );
  });

  testWidgets('a deletion below holds the place', (tester) async {
    await expectHeld(tester, (rows) => [...rows]..removeAt(197));
  });

  testWidgets('a next day arriving holds the place', (tester) async {
    await expectHeld(
      tester,
      (rows) => [...rows, _message(100000, author: 'b')],
    );
  });

  testWidgets('older history arriving holds the place', (tester) async {
    await expectHeld(
      tester,
      (rows) => [for (var i = -20; i <= 0; i++) _message(i), ...rows],
    );
  });

  testWidgets('at the newest message the list still follows', (tester) async {
    sizeViewport(tester);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final rows = _channel();
    await _show(tester, controller, rows);
    await _show(tester, controller, [...rows, _message(201, content: _tall)]);

    expect(controller.offset, 0);
    expect(find.text(_tall, findRichText: true), findsOneWidget);
  });

  for (final (what, shrunk) in [('deleted', null), ('cut short', 'short')]) {
    testWidgets('a tall newest row $what below leaves no gap', (tester) async {
      sizeViewport(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final rows = _channel();
      final tall = _message(201, content: List.filled(30, 'tall').join('\n'));
      await _show(tester, controller, [...rows, tall]);
      controller.jumpTo(300);
      await tester.pump();

      await tester.pumpWidget(
        app(
          transcript(
            controller: controller,
            count: 0,
            atLatest: false,
            rows: [
              ...rows,
              if (shrunk != null) _message(201, content: shrunk),
            ],
          ),
        ),
      );

      expect(controller.offset, greaterThanOrEqualTo(0));
    });
  }

  for (final jump in [300.0, 320.0]) {
    testWidgets('a $jump px frame as rows arrive does not pass them', (
      tester,
    ) async {
      sizeViewport(tester);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final rows = _channel();
      await _show(tester, controller, rows);
      controller.jumpTo(320);
      await tester.pump();
      final before = _onScreen(tester, rows);
      final arrived = [...rows, for (var i = 201; i <= 240; i++) _message(i)];

      controller.jumpTo(320 - jump);
      await _show(tester, controller, arrived);

      expect(find.text('line 240', findRichText: true), findsNothing);
      expect(controller.offset, greaterThan(320));
      final after = _onScreen(tester, arrived);
      final both = before.keys.where(after.containsKey).toList();
      expect(both, isNotEmpty);
      for (final id in both) {
        expect(after[id], moreOrLessEquals(before[id]! - jump, epsilon: 0.01));
      }
    });
  }
}
