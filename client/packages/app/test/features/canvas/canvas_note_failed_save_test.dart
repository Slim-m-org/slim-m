// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A note whose save is refused, or that is scrolled away while typed: nothing typed is lost and nothing is sent twice.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_note_in_place_support.dart';
import 'canvas_pane_harness.dart';

void main() {
  group('a refused placement while the next note is typed', () {
    testWidgets(
      'keeps the note being typed and returns the refused text after it',
      (tester) async {
        final gate = Completer<void>();
        final fixture = await openNotePane(
          tester,
          tool: 'Pen',
          placeStatus: 403,
        );
        fixture.refuseGate = gate;
        await tester.tap(find.bySemanticsLabel('Note'));
        await tester.pump();
        await clickWorld(tester, onNotePoint);
        await pumpFrames(tester, frames: 15);
        await typeNote(tester, 'first');

        await clickWorld(tester, emptyPoint);
        await pumpFrames(tester, frames: 15);
        await typeNote(tester, 'second');
        gate.complete();
        await pumpFrames(tester, frames: 30);

        expect(find.text('second'), findsOneWidget);
        expect(find.text('first'), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await pumpFrames(tester, frames: 30);

        expect(find.text('first'), findsOneWidget);
      },
    );
  });

  group('a note panned out of view while typed', () {
    testWidgets('is committed once, even when the server refuses it', (
      tester,
    ) async {
      final fixture = await openNotePane(
        tester,
        note: inPlaceNote(),
        opsStatus: 403,
      );
      await openNoteEditor(tester);
      await typeNote(tester, 'changed');

      final document = surfaceDocument(tester);
      document.setCamera(document.camera.copyWith(x: 5000));
      await pumpFrames(tester, frames: 60);

      expect(
        fixture.attemptedOps.where((op) => op['kind'] == 'edit'),
        hasLength(1),
      );
    });
  });

  group('a reopened draft', () {
    testWidgets('is committed as typed, not dropped as unchanged', (
      tester,
    ) async {
      await openNotePane(tester, tool: 'Pen', placeStatus: 403);
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pump();
      await clickWorld(tester, onNotePoint);
      await pumpFrames(tester, frames: 15);
      await typeNote(tester, 'typed');
      await commitNoteWithKeys(tester);
      await pumpFrames(tester, frames: 30);
      expect(noteEditorRect, findsOneWidget);

      await commitNoteWithKeys(tester);
      await pumpFrames(tester, frames: 30);

      expect(find.text('typed'), findsOneWidget);
      expect(noteEditorRect, findsOneWidget);
    });
  });

  group('a refused draft scrolled out of view', () {
    testWidgets('is sent once, not again on every frame', (tester) async {
      final fixture = await openNotePane(tester, tool: 'Pen', placeStatus: 403);
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pump();
      await clickWorld(tester, onNotePoint);
      await pumpFrames(tester, frames: 15);
      await typeNote(tester, 'typed');
      await commitNoteWithKeys(tester);
      await pumpFrames(tester, frames: 30);
      final before = fixture.placeAttempts;

      final document = surfaceDocument(tester);
      document.setCamera(document.camera.copyWith(x: 5000));
      await pumpFrames(tester, frames: 60);

      expect(fixture.placeAttempts - before, 1);
    });
  });

  group('text typed while an earlier edit is on its way', () {
    testWidgets('is sent after the first reply, not dropped', (tester) async {
      final gate = Completer<void>();
      final fixture = await openNotePane(tester, note: inPlaceNote());
      fixture.opsGate = gate;
      await openNoteEditor(tester);
      await typeNote(tester, 'one');
      await commitNoteWithKeys(tester);
      await typeNote(tester, 'one two');
      await commitNoteWithKeys(tester);

      gate.complete();
      await pumpFrames(tester, frames: 30);

      final edits = [
        for (final op in fixture.postedOps)
          if (op['kind'] == 'edit') op['props'],
      ];
      expect(edits.map((p) => (p as Map)['text']), ['one', 'one two']);
    });
  });
}
