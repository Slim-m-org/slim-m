// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Typed text whose request landed without an answer, or met an object that was erased, deleted or placed again meanwhile.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_typing_support.dart';

void main() {
  typingTest('text saved into a note someone erased comes back as a draft', (
    rig,
    _,
  ) async {
    rig.server.holdsFrames = true;
    rig.server.erase('X');
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();

    // The server took the edit, which changes nothing on an erased note.
    expect(rig.document.noteTextOf('X'), isNull);
    expect(rig.openText, 'one');
    await rig.commit();
    await rig.settle();
    expect(rig.server.texts, ['yy', 'tt', 'one']);
  });

  typingTest('a box whose answers were all lost stays where it landed', (
    rig,
    _,
  ) async {
    final id = await rig.landUnheard('one');
    await rig.outlast();

    expect(rig.document.textBoxOf(id)?.text, 'one');
    expect(rig.openText, isNull);
    expect(rig.error, isNull);
  });

  typingTest('a box removed while it is placed again unheard is not blank', (
    rig,
    gate,
  ) async {
    rig.server.reply = (_) => 409;
    await rig.newBox('one');
    rig.server
      ..reply = gate.call
      ..answered = (_) => false;
    await rig.commit();
    final id = rig.server.sent.last.id;
    gate.answer(201);
    await rig.tester.pump(const Duration(seconds: 1));
    await rig.settle();
    await rig.doubleClick(emptyBoard + const Offset(20, 12));
    await rig.type('one two');
    rig.server.remove(id);
    await rig.settle();
    expect(rig.openText, 'one two');

    gate.answer(201);
    await rig.settle();
    expect(rig.server.textOf(id), 'one');
    expect(rig.document.textBoxOf(id)?.text, 'one');
    await rig.escape();
    await rig.wait();
  });

  typingTest('undo never blanks a box whose earlier text is not known', (
    rig,
    _,
  ) async {
    rig.server.holdsFrames = true;
    final id = await rig.landUnheard('one');
    await rig.outlast();
    expect(rig.openText, 'one');

    await rig.type('two');
    rig.server
      ..reply = null
      ..holdsFrames = false
      ..deliver();
    await rig.commit();
    await rig.outlast();
    rig.server
      ..reply = null
      ..answered = null;
    await rig.tester.pump(const Duration(seconds: 12));
    await rig.settle();
    expect(rig.server.textOf(id), 'two');

    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.textOf(id), isNot(''));
  });

  for (final reopened in [false, true]) {
    typingTest(
      'a box deleted before a late try lands is deleted again (reopened: $reopened)',
      (rig, _) async {
        final id = await rig.landUnheard('one');
        if (reopened) {
          await rig.close();
          await rig.open();
        }
        await rig.ops.deleteObjects([id]);
        expect(rig.server.textOf(id), isNull);

        rig.server.answered = null;
        await rig.tester.pump(const Duration(seconds: 12));
        await rig.settle();

        expect(rig.server.texts, ['xx', 'yy', 'tt']);
        expect(rig.document.isAlive(id), isFalse);
      },
    );
  }

  typingTest('a box deleted whose late try lands unheard is deleted again', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newBox('one');
    final id = rig.server.sent.single.id;
    unawaited(rig.ops.deleteObjects([id]));
    await rig.settle();

    rig.server.answered = (_) => false;
    gate.answer(201);
    await rig.settle();
    await rig.outlast();

    expect(rig.server.texts, ['xx', 'yy', 'tt']);
  });

  typingTest('undo of a delete tried twice places the note once', (
    rig,
    _,
  ) async {
    await rig.ops.deleteObjects(['X']);
    rig.server.answered = (_) => false;
    unawaited(rig.ops.undo());
    await rig.tester.pump(const Duration(seconds: 12));
    await rig.settle();
    expect(rig.error, 'That could not be undone.');

    rig.server.answered = null;
    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.texts, unorderedEquals(['xx', 'yy', 'tt']));
  });

  typingTest('undo of a delete may finish after the canvas closed', (
    rig,
    gate,
  ) async {
    await rig.ops.deleteObjects(['X']);
    rig.server.reply = gate.call;
    Object? thrown;
    unawaited(rig.ops.undo().catchError((Object e) => thrown = e));
    await rig.settle();
    await rig.close();
    gate.answer(201);
    await rig.settle();

    expect(thrown, isNull);
    expect(rig.server.texts, contains('xx'));
  });

  typingTest('text sent again for a box that is gone makes one box', (
    rig,
    gate,
  ) async {
    rig.server.holdsFrames = true;
    final id = await rig.landUnheard('one');
    await rig.outlast();
    rig.server
      ..erase(id)
      ..answered = null
      ..reply = gate.call;
    await rig.commit();

    // Newer text is typed into it before the server says that the id is spent.
    await rig.doubleClick(emptyBoard + const Offset(20, 12));
    await rig.type('one two');
    await rig.commit();
    while (!gate.isEmpty) {
      gate.answer(201);
      await rig.settle();
    }

    expect(rig.server.texts, ['xx', 'yy', 'tt', 'one two']);
  });

  typingTest('text open again when its box turns out to be gone stays open', (
    rig,
    gate,
  ) async {
    rig.server.holdsFrames = true;
    final id = await rig.landUnheard('one');
    await rig.outlast();
    rig.server
      ..erase(id)
      ..answered = null
      ..reply = gate.call;
    await rig.commit();
    await rig.doubleClick(emptyBoard + const Offset(20, 12));
    await rig.type('one two');
    gate.answer(201);
    await rig.settle();

    expect(rig.openText, 'one two');
    expect(gate.isEmpty, isTrue);
    rig.server.reply = null;
    await rig.commit();
    await rig.settle();
    expect(rig.server.texts, ['xx', 'yy', 'tt', 'one two']);
  });

  typingTest('a box removed under its editor is not placed by a late try', (
    rig,
    _,
  ) async {
    final id = await rig.landUnheard('one');
    await rig.doubleClick(emptyBoard + const Offset(20, 12));
    await rig.type('one two');
    rig.server.remove(id);
    await rig.settle();
    expect(rig.error, 'That text was removed while you were editing it.');

    rig.server.answered = null;
    await rig.tester.pump(const Duration(seconds: 12));
    await rig.settle();
    expect(rig.server.texts, ['xx', 'yy', 'tt']);
  });

  for (final reopened in [false, true]) {
    typingTest(
      'an edit that landed unheard is what the board shows (reopened: $reopened)',
      (rig, _) async {
        rig.server
          ..answered = ((_) => false)
          ..holdsFrames = true;
        await rig.doubleClick(boxT);
        await rig.type('one');
        await rig.commit();
        if (reopened) {
          await rig.close();
          await rig.open();
        }
        await rig.outlast();
        rig.server.reply = null;
        await rig.escape();
        expect(rig.document.textBoxOf('T')?.text, 'one');
      },
    );
  }

  typingTest('a board read behind a save shows the text once it is saved', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(boxT);
    await rig.type('one');
    await rig.commit();
    unawaited(rig.ops.onRemoveFailed!());
    await rig.settle();
    rig.server.holdsFrames = true;
    gate.answer(201);
    await rig.settle();

    expect(rig.document.textBoxOf('T')?.text, 'one');
  });

  typingTest('Escape after a tick shows the text that is still being sent', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newNote(emptyBoard);
    await rig.type('- [ ] one');
    await rig.commit();
    final id = rig.server.sent.single.id;
    await rig.tool('Pan');
    await rig.tick(id);
    expect(rig.document.noteTextOf(id), '- [x] one');

    await rig.doubleClick(emptyBoard);
    await rig.escape();
    expect(rig.document.noteTextOf(id), '- [ ] one');
    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();
    expect(rig.server.textOf(id), '- [ ] one');
  });

  typingTest('a new box erased before its answer comes says it was removed', (
    rig,
    _,
  ) async {
    rig.server.holdsFrames = true;
    final id = await rig.landUnheard('one');
    rig.server.erase(id);
    await rig.tester.pump(const Duration(seconds: 1));
    await rig.settle();

    expect(rig.error, 'That was removed while it was being saved.');
    expect(rig.openText, 'one');
    rig.server.answered = null;
  });

  typingTest('a box deleted, then placed by a late try unheard, is one box', (
    rig,
    _,
  ) async {
    final id = await rig.landUnheard('one');
    rig.server.remove(id);
    await rig.settle();
    rig.server.holdsFrames = true;
    // Deleting freed the id, so this try places it once more.
    await rig.tester.pump(const Duration(seconds: 12));
    await rig.settle();
    expect(rig.openText, 'one');

    rig.server.answered = null;
    await rig.commit();
    expect(rig.server.texts, ['xx', 'yy', 'tt', 'one']);
    expect(rig.document.textBoxOf(id)?.text, 'one');
  });

  typingTest('a box erased as it is saved again is placed anew once', (
    rig,
    _,
  ) async {
    rig.server.holdsFrames = true;
    final id = await rig.landUnheard('one');
    rig.server
      ..erase(id)
      ..reply = (_) => 503;
    await rig.doubleClick(emptyBoard + const Offset(20, 12));
    await rig.type('one');
    // Committed after the board heard of it, before the editor went with the box.
    rig.server.deliver();
    await rig.commit();

    rig.server
      ..reply = null
      ..answered = null;
    await rig.tester.pump(const Duration(seconds: 12));
    await rig.settle();
    if (rig.openText != null) await rig.commit();
    expect(rig.server.texts, ['xx', 'yy', 'tt', 'one']);
  });
}
