// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A note typed in where it sits: the field is the note's own rect at every zoom, a tap outside commits,
/// a draft sends nothing until it is committed, and the style bar and task boxes each send one edit.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/widgets/canvas_note_blocks.dart';
import 'package:slimm_app/src/features/canvas/widgets/canvas_note_spans.dart';
import 'package:slimm_app/src/features/canvas/widgets/canvas_selection_bar.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_note_in_place_support.dart';
import 'canvas_pane_harness.dart';

void main() {
  group('the field is the note', () {
    for (final zoom in [1.0, 2.0]) {
      testWidgets('its rect equals the note rect at zoom $zoom', (
        tester,
      ) async {
        await openNotePane(tester, note: inPlaceNote());
        final document = surfaceDocument(tester)..setCamera(Camera(zoom: zoom));
        await tester.pump();
        await openNoteEditor(tester);
        await pumpFrames(tester, frames: 20);

        expect(document.editingObjectId.value, 'note');
        expect(tester.getRect(noteEditorRect), noteRectOnScreen(tester));
      });
    }

    testWidgets('a note too small to read is typed into in a larger field', (
      tester,
    ) async {
      await openNotePane(tester, note: inPlaceNote());
      final document = surfaceDocument(tester)
        ..setCamera(const Camera(zoom: 0.5));
      await tester.pump();
      final camera = document.camera;
      await openNoteEditor(tester);
      await pumpFrames(tester, frames: 30);

      final note = noteRectOnScreen(tester);
      final field = tester.getRect(noteEditorRect);
      expect(document.camera, camera);
      expect(field.topLeft, note.topLeft);
      expect(field.width, greaterThan(note.width));
      final text = tester.widget<EditableText>(noteEditable);
      expect(text.style.fontSize, greaterThanOrEqualTo(15 - 0.01));
    });

    testWidgets('it follows a remote move of the note', (tester) async {
      await openNotePane(tester, note: inPlaceNote());
      await openNoteEditor(tester);

      surfaceDocument(tester)
        ..moveObject('note', 160, 140, 330, 210)
        ..refresh();
      await tester.pump();

      expect(tester.getRect(noteEditorRect), noteRectOnScreen(tester));
    });

    testWidgets('the note grows with the text typed and never shrinks', (
      tester,
    ) async {
      await openNotePane(tester, note: inPlaceNote());
      await openNoteEditor(tester);
      final before = surfaceDocument(tester).objectBounds('note')!.h;

      await typeNote(
        tester,
        List.filled(40, 'a long line of words').join('\n'),
      );
      final grown = surfaceDocument(tester).objectBounds('note')!.h;
      expect(grown, greaterThan(before));

      await typeNote(tester, 'short');
      expect(surfaceDocument(tester).objectBounds('note')!.h, grown);
    });
  });

  group('committing', () {
    testWidgets('a tap outside commits one edit', (tester) async {
      final fixture = await openNotePane(tester, note: inPlaceNote());
      await openNoteEditor(tester);
      await typeNote(tester, 'after');

      await clickWorld(tester, emptyPoint);
      await pumpFrames(tester);

      expect(noteEditorRect, findsNothing);
      final edits = fixture.postedOps.where((op) => op['kind'] == 'edit');
      expect(edits, hasLength(1));
      expect((edits.single['props'] as Map)['text'], 'after');
    });

    testWidgets('Escape cancels and restores the box', (tester) async {
      final fixture = await openNotePane(tester, note: inPlaceNote());
      await openNoteEditor(tester);
      await typeNote(
        tester,
        List.filled(40, 'a long line of words').join('\n'),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpFrames(tester);

      expect(fixture.postedOps, isEmpty);
      expect(surfaceDocument(tester).objectBounds('note')!.h, 210);
      expect(surfaceDocument(tester).editingObjectId.value, isNull);
    });

    testWidgets('a lock during the edit keeps the field open', (tester) async {
      await openNotePane(tester, note: inPlaceNote(), opsStatus: 409);
      await openNoteEditor(tester);
      await typeNote(tester, 'after');

      await commitNoteWithKeys(tester);

      expect(noteEditorRect, findsOneWidget);
    });
  });

  group('a draft note', () {
    Future<void> placeWithNoteTool(WidgetTester tester) async {
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pump();
      await clickWorld(tester, onNotePoint);
      await pumpFrames(tester, frames: 15);
    }

    testWidgets('sends nothing until it is committed', (tester) async {
      final fixture = await openNotePane(tester, tool: 'Pen');
      await placeWithNoteTool(tester);

      expect(noteEditorRect, findsOneWidget);
      await typeNote(tester, 'typed');
      expect(fixture.posted, isEmpty);

      await commitNoteWithKeys(tester);
      await pumpFrames(tester);
      expect(fixture.posted, hasLength(1));
      expect(fixture.posted.single['kind'], 'note');
      expect((fixture.posted.single['props'] as Map)['text'], 'typed');
    });

    testWidgets('Escape discards it', (tester) async {
      final fixture = await openNotePane(tester, tool: 'Pen');
      await placeWithNoteTool(tester);
      await typeNote(tester, 'typed');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpFrames(tester);

      expect(noteEditorRect, findsNothing);
      expect(fixture.posted, isEmpty);
      expect(surfaceDocument(tester).objectCount.value, 0);
    });

    testWidgets('a refused place keeps the typed text in an open draft', (
      tester,
    ) async {
      final fixture = await openNotePane(tester, tool: 'Pen', placeStatus: 403);
      await placeWithNoteTool(tester);
      await typeNote(tester, 'typed');

      await commitNoteWithKeys(tester);
      await pumpFrames(tester, frames: 30);

      expect(fixture.posted, isEmpty);
      expect(noteEditorRect, findsOneWidget);
      expect(find.text('typed'), findsOneWidget);
    });
  });

  group('the style bar', () {
    testWidgets('shows over a selected note and one tap sends one edit', (
      tester,
    ) async {
      final fixture = await openNotePane(tester, note: inPlaceNote());
      await clickWorld(tester, onNotePoint);
      expect(
        find.byWidgetPredicate((w) => w is CanvasSelectionBar),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Colours'));
      await pumpFrames(tester);
      await tester.tap(find.text('Solid'));
      await pumpFrames(tester);

      final edits = fixture.postedOps.where((op) => op['kind'] == 'edit');
      expect(edits, hasLength(1));
      expect(edits.single['props'], {'fill_opacity': 1});
      expect(surfaceDocument(tester).noteStyleOf('note')!.fillOpacity, 1);
    });

    testWidgets('offers the amber fill once', (tester) async {
      await openNotePane(tester, note: inPlaceNote());
      await clickWorld(tester, onNotePoint);
      await tester.tap(find.byTooltip('Colours'));
      await pumpFrames(tester);

      expect(find.byTooltip('Default fill'), findsOneWidget);
      // The text colour row keeps its own amber.
      expect(find.byTooltip('Amber'), findsOneWidget);
    });

    testWidgets('a server that replaces edit props gets no style bar', (
      tester,
    ) async {
      await openNotePane(tester, note: inPlaceNote(), noteStyle: false);
      await clickWorld(tester, onNotePoint);
      expect(
        find.byWidgetPredicate((w) => w is CanvasSelectionBar),
        findsNothing,
      );
    });

    testWidgets('a server that replaces edit props gets no bar while editing', (
      tester,
    ) async {
      await openNotePane(tester, note: inPlaceNote(), noteStyle: false);
      await openNoteEditor(tester);

      expect(
        find.byWidgetPredicate((w) => w is CanvasSelectionBar),
        findsNothing,
      );
    });

    testWidgets('undo puts the old style back with one more edit', (
      tester,
    ) async {
      final fixture = await openNotePane(tester, note: inPlaceNote());
      await clickWorld(tester, onNotePoint);
      await tester.tap(find.byTooltip('Colours'));
      await pumpFrames(tester);
      await tester.tap(find.text('Clear'));
      await pumpFrames(tester);

      await tester.tap(find.bySemanticsLabel('Undo'));
      await pumpFrames(tester);

      expect(
        fixture.postedOps.where((op) => op['kind'] == 'edit'),
        hasLength(2),
      );
      expect((fixture.postedOps.last['props'] as Map)['fill_opacity'], isNull);
      expect(surfaceDocument(tester).noteStyleOf('note')!.fillOpacity, isNull);
    });

    testWidgets("someone else's note shows no bar to a plain member", (
      tester,
    ) async {
      await openNotePane(tester, note: inPlaceNote(authorId: 'other'));
      await clickWorld(tester, onNotePoint);

      expect(
        find.byWidgetPredicate((w) => w is CanvasSelectionBar),
        findsNothing,
      );
    });
  });

  group('links', () {
    const text = 'https://example.com';
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');

    Offset linkAt(WidgetTester tester) {
      final bounds = surfaceDocument(tester).objectBounds('note')!;
      final painter = layoutNoteText(
        buildNoteSpans(text, const TextStyle(), _spanStyle),
        fontSize: noteTextSizeOf(
          noteFontSizeFor(bounds.w, bounds.h),
          const CanvasNoteStyle(),
        ),
        width: bounds.w - noteWorldPad * 2,
      );
      final rect = painter
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 5),
          )
          .first
          .toRect();
      return Offset(bounds.x + noteWorldPad, bounds.y + noteWorldPad) +
          rect.center;
    }

    testWidgets('a first click selects the note and a click on it opens', (
      tester,
    ) async {
      final launched = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (
        call,
      ) async {
        launched.add(call);
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          launcher,
          null,
        ),
      );
      await openNotePane(tester, note: inPlaceNote(text: text));

      await clickWorld(tester, linkAt(tester));
      expect(surfaceDocument(tester).selectedObjectId.value, 'note');
      expect(launched.where((c) => c.method == 'launch'), isEmpty);

      await tester.pump(const Duration(seconds: 1));
      await clickWorld(tester, linkAt(tester));
      expect(launched.where((c) => c.method == 'launch'), hasLength(1));
    });
  });

  group('task boxes', () {
    const text = '- [ ] one\n- [x] two';

    Offset boxOf(WidgetTester tester, int index) {
      final document = surfaceDocument(tester);
      final bounds = document.objectBounds('note')!;
      final painter = layoutNoteText(
        buildNoteSpans(text, const TextStyle(), _spanStyle),
        fontSize: noteTextSizeOf(
          noteFontSizeFor(bounds.w, bounds.h),
          const CanvasNoteStyle(),
        ),
        width: bounds.w - noteWorldPad * 2,
      );
      final rect = noteChecksOf(painter)[index].rect;
      return Offset(bounds.x + noteWorldPad, bounds.y + noteWorldPad) +
          rect.center;
    }

    testWidgets('ticking a box sends one edit with that line rewritten', (
      tester,
    ) async {
      final fixture = await openNotePane(tester, note: inPlaceNote(text: text));

      await clickWorld(tester, boxOf(tester, 0));
      await pumpFrames(tester);

      final edits = fixture.postedOps.where((op) => op['kind'] == 'edit');
      expect(edits, hasLength(1));
      expect((edits.single['props'] as Map)['text'], '- [x] one\n- [x] two');
      expect(noteEditorRect, findsNothing);
    });

    testWidgets('a person who may not edit the note ticks nothing', (
      tester,
    ) async {
      final fixture = await openNotePane(
        tester,
        note: inPlaceNote(text: text, authorId: 'other'),
      );

      await clickWorld(tester, boxOf(tester, 0));
      await pumpFrames(tester);

      expect(fixture.postedOps, isEmpty);
    });
  });

  test('toggling flips only the named line', () {
    expect(toggleNoteTask('- [ ] a\n- [x] b', 1), '- [ ] a\n- [ ] b');
    expect(toggleNoteTask('- [ ] a', 0), '- [x] a');
    expect(toggleNoteTask('plain', 0), isNull);
    expect(toggleNoteTask('- [ ] a', 4), isNull);
  });

  test('a link is found where it is drawn', () {
    final painter = layoutNoteText(
      buildNoteSpans(
        'see https://example.com now',
        const TextStyle(fontSize: 18),
        _spanStyle,
      ),
      fontSize: 18,
      width: 600,
    );
    final box = painter
        .getBoxesForSelection(
          const TextSelection(baseOffset: 6, extentOffset: 12),
        )
        .first
        .toRect();
    expect(noteLinkAt(painter, box.center), 'https://example.com');
    expect(noteLinkAt(painter, const Offset(590, 5)), isNull);
  });
}

const _spanStyle = NoteSpanStyle(
  knownUsernames: {},
  mentionInk: Colors.blue,
  mentionFill: Colors.blueGrey,
  linkInk: Colors.blue,
);
