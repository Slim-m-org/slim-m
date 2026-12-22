// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A box returned after a refused placement waits for whatever is being typed, and a reopened text box can be sent again.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/async_wait.dart';
import 'canvas_note_in_place_support.dart';
import 'canvas_pane_harness.dart';
import 'canvas_text_pane_support.dart';

Future<CanvasPaneFixture> _open(
  WidgetTester tester, {
  int placeStatus = 201,
}) async {
  final fixture = CanvasPaneFixture(placeStatus: placeStatus);
  final container = fixture.container();
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  await pumpCanvasPane(tester, container);
  await pumpFrames(tester);
  return fixture;
}

Future<void> _typeNoteAt(WidgetTester tester, Offset world, String text) async {
  await tester.tap(find.bySemanticsLabel('Note'));
  await tester.pump();
  await clickWorld(tester, world);
  await pumpFrames(tester, frames: 15);
  await typeNote(tester, text);
}

void main() {
  testWidgets('a refused note waits for the text box being typed', (
    tester,
  ) async {
    final gate = Completer<void>();
    final fixture = await _open(tester, placeStatus: 403);
    fixture.refuseGate = gate;
    await _typeNoteAt(tester, const Offset(150, 150), 'the note');
    await commitNoteWithKeys(tester);
    await placeWithTool(tester, const Offset(700, 500));
    await tester.enterText(field, 'the box');

    gate.complete();
    await pumpFrames(tester, frames: 30);

    expect(noteEditorRect, findsNothing);
    expect(editor, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFrames(tester, frames: 30);
    expect(noteEditorRect, findsOneWidget);
  });

  testWidgets('a refused text box waits for the note being typed', (
    tester,
  ) async {
    final gate = Completer<void>();
    final fixture = await _open(tester, placeStatus: 403);
    fixture.refuseGate = gate;
    await placeWithTool(tester, const Offset(150, 150));
    await tester.enterText(field, 'the box');
    await commit(tester);
    await _typeNoteAt(tester, const Offset(700, 500), 'the note');

    gate.complete();
    await pumpFrames(tester, frames: 30);

    expect(editor, findsNothing);
    expect(noteEditorRect, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFrames(tester, frames: 30);
    expect(editor, findsOneWidget);
  });

  testWidgets('a box committed while another saves can still be sent', (
    tester,
  ) async {
    final gate = Completer<void>();
    final fixture = await _open(tester);
    fixture.placeGate = gate;
    await placeWithTool(tester, const Offset(150, 150));
    await tester.enterText(field, 'first');
    final next = await tester.startGesture(
      screenFor(tester, const Offset(600, 400)),
    );
    await next.up();
    await pumpFrames(tester);
    await tester.enterText(field, 'second');
    await commit(tester);
    gate.complete();
    await pumpFrames(tester, frames: 30);

    await commit(tester);
    await pumpFrames(tester, frames: 30);

    expect(fixture.posted.map((p) => (p['props'] as Map)['text']), [
      'first',
      'second',
    ]);
    expect(editor, findsNothing);
  });

  testWidgets('a text box reopened after a refusal is sent again as it is', (
    tester,
  ) async {
    final fixture = await _open(tester, placeStatus: 403);
    await placeWithTool(tester, const Offset(150, 150));
    await tester.enterText(field, 'typed');
    await commit(tester);
    await pumpFrames(tester, frames: 30);
    expect(editor, findsOneWidget);
    final before = fixture.placeAttempts;

    await commit(tester);
    await pumpFrames(tester, frames: 30);

    expect(fixture.placeAttempts - before, 1);
    expect(editor, findsOneWidget);
  });
}
