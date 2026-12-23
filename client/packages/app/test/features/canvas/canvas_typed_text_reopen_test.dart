// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Text waiting behind a slow save when something else happens to its object: the canvas is closed and opened again, someone removes it, or it is undone or ticked.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_typed_text.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_typing_support.dart';

List<String> _log(TypingRig rig) => [for (final s in rig.server.sent) '$s'];

String? _onBoard(TypingRig rig, String id) =>
    rig.document.noteTextOf(id) ?? rig.document.textBoxOf(id)?.text;

String? _error(TypingRig rig) => rig.container.read(rig.engine).error;

/// Object [id] with 'one' on its way and 'one two' waiting behind it, no editor open.
Future<void> _twoEdits(TypingRig rig, Gate gate, String id, Offset at) async {
  rig.server.reply = gate.call;
  await rig.doubleClick(at);
  await rig.type('one');
  await rig.commit();
  await rig.doubleClick(at);
  await rig.type('one two');
  await rig.commit();
}

/// Sends what is typed in note X and leaves it with no editor open.
Future<void> _leaveX(TypingRig rig) async {
  await rig.doubleClick(noteY);
  await rig.escape();
  expect(rig.openText, isNull);
}

/// Text box T saved as 'b' over its first 'tt', so there is a step to undo.
Future<void> _saveB(TypingRig rig) async {
  await rig.doubleClick(boxT);
  await rig.type('b');
  await rig.commit();
  expect(rig.server.textOf('T'), 'b');
}

/// A new text box 'one' that is on the server, with 'one two' refused because [gone] took it before it could be saved.
Future<String> _newBoxGone(
  TypingRig rig,
  Gate gate,
  void Function(String id) gone,
) async {
  rig.server.reply = gate.call;
  await rig.doubleClick(emptyBoard);
  await rig.type('one');
  await rig.commit();
  final id = rig.server.sent.single.id;
  await rig.doubleClick(emptyBoard + const Offset(20, 12));
  await rig.type('one two');
  await rig.commit();
  gate.answer(201);
  await rig.settle();
  gone(id);
  await rig.settle();
  gate.answer(201);
  await rig.settle();
  return id;
}

void main() {
  typingTest('a new note put back on a board that starts over leaves the chat '
      'box its keyboard', (rig, _) async {
    await rig.newNote(emptyBoard);
    await rig.type('one');
    rig.server.fixture.opsReset = true;
    unawaited(rig.sync.catchUp());
    for (var i = 0; i < 20 && rig.openText != null; i++) {
      await rig.tester.pump();
    }
    rig.server.fixture.opsReset = false;
    expect(rig.openText, isNull);
    rig.chatFocus.requestFocus();
    await rig.settle();
    expect(rig.openText, 'one');
    expect(rig.chatHasKeyboard, isTrue);
  });

  for (final (id, at) in [('X', noteX), ('T', boxT)]) {
    typingTest('$id: waiting text refused after the canvas reopened is shown', (
      rig,
      gate,
    ) async {
      await _twoEdits(rig, gate, id, at);
      await rig.close();
      await rig.open();
      expect(_onBoard(rig, id), 'one two');

      gate.answer(201);
      await rig.settle();
      gate.answer(403);
      await rig.settle();

      expect(rig.openText, 'one two');
      expect(_onBoard(rig, id), 'one');
      expect(_error(rig), 'That text is not saved yet.');

      rig.server.reply = null;
      await rig.commit();
      expect(rig.server.textOf(id), 'one two');
    });
  }

  typingTest('text of a new box someone deleted is saved as one box again', (
    rig,
    gate,
  ) async {
    final id = await _newBoxGone(rig, gate, rig.server.remove);
    expect(rig.openText, 'one two');

    rig.server.reply = null;
    await rig.commit();

    expect(rig.openText, isNull);
    expect(rig.server.purged, isEmpty);
    expect(rig.server.texts, ['xx', 'yy', 'tt', 'one two']);
    // Deleting freed the id.
    expect(rig.server.sent.last.kind, 'place');
    expect(_onBoard(rig, id), 'one two');
  });

  typingTest('a new note someone erases before its reply can come back', (
    rig,
    gate,
  ) async {
    late final String id;
    rig.server.landed = (request) => rig.server.erase(id = request.id);
    await rig.newNote(emptyBoard);
    await rig.type('one');
    await rig.commit();
    await rig.settle();

    expect(rig.document.isAlive(id), isFalse);
    expect(rig.server.purged, isEmpty);
    expect(rig.openText, isNull);
  });

  typingTest('text waiting for a box someone erases before its reply is kept', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(emptyBoard);
    await rig.type('one');
    await rig.commit();
    await rig.doubleClick(emptyBoard + const Offset(20, 12));
    await rig.type('one two');
    await rig.commit();
    rig.server.landed = (request) {
      rig.server.landed = null;
      rig.server.erase(request.id);
    };
    gate.answer(201);
    await rig.settle();

    expect(rig.server.purged, isEmpty);
    expect(rig.openText, 'one two');
    rig.server.reply = null;
    await rig.commit();
    expect(rig.server.texts, ['xx', 'yy', 'tt', 'one two']);
  });

  typingTest('a box deleted before its turn to be placed is never sent', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newNote(emptyBoard);
    await rig.type('first');
    await rig.commit();
    await rig.tool('Pan');
    const second = Offset(1000, 300);
    await rig.doubleClick(second);
    await rig.type('second');
    await rig.commit();
    await rig.delete(second + const Offset(20, 12));

    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();

    expect(_log(rig), ['place new "first"']);
    expect(rig.openText, isNull);
  });

  typingTest('undo waits for text on its way, which is the newest step', (
    rig,
    gate,
  ) async {
    await _saveB(rig);
    await _twoEdits(rig, gate, 'T', boxT);

    unawaited(rig.ops.undo());
    await rig.settle();
    expect(_onBoard(rig, 'T'), 'one two');
    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();
    expect(rig.server.textOf('T'), 'one');
    expect(_onBoard(rig, 'T'), 'one');

    for (final text in ['b', 'tt']) {
      await rig.ops.undo();
      expect(rig.server.textOf('T'), text);
    }
    expect(rig.ops.canUndo, isFalse);
    for (final text in ['b', 'one', 'one two']) {
      await rig.ops.redo();
      expect(rig.server.textOf('T'), text);
    }
  });

  typingTest('an undo of a note closes the editor its text was saving in', (
    rig,
    gate,
  ) async {
    await rig.doubleClick(noteX);
    await rig.type('b');
    await rig.commit();
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();

    unawaited(rig.ops.undo());
    await rig.settle();
    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();

    expect(rig.openText, isNull);
    expect(rig.server.textOf('X'), 'b');
    expect(_onBoard(rig, 'X'), 'b');
  });

  typingTest('an undo changes nothing when the text it waits for is refused', (
    rig,
    gate,
  ) async {
    await _saveB(rig);
    await _twoEdits(rig, gate, 'T', boxT);
    unawaited(rig.ops.undo());
    await rig.settle();

    gate.answer(201);
    await rig.settle();
    gate.answer(403);
    await rig.settle();

    expect(_log(rig).skip(1), ['edit T "one"', 'edit T "one two"']);
    expect(_onBoard(rig, 'T'), 'one');
    expect(rig.openText, 'one two');
    expect(rig.ops.canUndo, isTrue);
  });

  typingTest('text typed while an undo waits is not undone by it', (
    rig,
    gate,
  ) async {
    await _saveB(rig);
    await _twoEdits(rig, gate, 'T', boxT);
    unawaited(rig.ops.undo());
    await rig.settle();
    await rig.doubleClick(boxT);
    await rig.type('three');
    await rig.commit();

    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();

    expect(_log(rig).skip(1), ['edit T "one"', 'edit T "three"']);
    expect(rig.server.textOf('T'), 'three');
  });

  typingTest('Escape on text an undo waits for drops the undo', (
    rig,
    gate,
  ) async {
    await _saveB(rig);
    await _twoEdits(rig, gate, 'T', boxT);
    unawaited(rig.ops.undo());
    await rig.settle();
    await rig.doubleClick(boxT);
    await rig.escape();
    expect(_onBoard(rig, 'T'), 'one');

    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();
    expect(rig.server.textOf('T'), 'one');
    await rig.ops.undo();
    expect(rig.ops.canUndo, isTrue);
    expect(rig.server.textOf('T'), 'b');
  });

  typingTest('a ticked box takes text still waiting with it', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('- [ ] a');
    await rig.commit();
    await rig.type('- [ ] a b');
    await _leaveX(rig);

    await rig.tick('X');
    expect(_onBoard(rig, 'X'), '- [x] a b');
    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();

    expect(_log(rig), ['edit X "- [ ] a"', 'edit X "- [x] a b"']);
    expect(rig.server.textOf('X'), '- [x] a b');
    expect(rig.openText, isNull);

    // Saved together, undone together.
    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.textOf('X'), '- [ ] a');
  });

  typingTest('a refused tick gives back the text that was refused before it', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('- [ ] a');
    await rig.commit();
    await _leaveX(rig);
    await rig.tick('X');

    gate.answer(403);
    await rig.settle();
    expect(rig.openText, isNull);
    gate.answer(403);
    await rig.settle();

    expect(rig.openText, '- [ ] a');
    expect(_onBoard(rig, 'X'), 'xx');
  });

  typingTest('deleting a box ends an undo that waits for its text', (
    rig,
    gate,
  ) async {
    await _saveB(rig);
    await _twoEdits(rig, gate, 'T', boxT);
    unawaited(rig.ops.undo());
    await rig.settle();
    await rig.delete(boxT);
    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();

    expect(_log(rig), ['edit T "b"', 'edit T "one"']);
    expect(rig.openText, isNull);
    expect(rig.container.read(canvasTextOutboxProvider).refused, isEmpty);
  });

  for (final (name, saved) in [
    ('that is saved', true),
    ('still on its way', false),
  ]) {
    typingTest('a clear that ends after leaving spares newer text $name', (
      rig,
      gate,
    ) async {
      rig.server.reply = gate.call;
      await rig.newBox('one');
      await rig.newNote(const Offset(1000, 600));
      await rig.type('two');
      await rig.commit();
      unawaited(rig.ops.clearBoard(rig.sync.fenceHead));
      await rig.settle();
      await rig.close();
      gate.answer(201);
      await rig.settle();

      await rig.open();
      await rig.doubleClick(emptyBoard + const Offset(20, 12));
      expect(rig.openText, 'one');
      await rig.type('one MORE');
      await rig.commit();
      if (saved) gate.answer(201, at: gate.length - 1);
      await rig.settle();
      while (!gate.isEmpty) {
        gate.answer(201);
        await rig.settle();
      }
      await rig.wait();

      expect(rig.server.texts, contains('one MORE'));
      expect(rig.server.texts, isNot(contains('two')));
      expect(rig.container.read(canvasTextOutboxProvider).refused, isEmpty);
    });
  }
}
