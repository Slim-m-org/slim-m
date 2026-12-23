// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Text waiting behind a request that is still running: shown on the board at once, gone with what the person deletes, and never in the way of the chat box.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_typing_support.dart';

List<String> _log(TypingRig rig) => [for (final s in rig.server.sent) '$s'];

String? _boxText(TypingRig rig, [String id = 'T']) =>
    rig.document.textBoxOf(id)?.text;

double _heightOnServer(TypingRig rig, String id) =>
    rig.server.model.objects[id]!.h;

/// Text box T with 'one' on its way and 'one two' waiting behind it, no editor open.
Future<void> _twoEditsOfT(TypingRig rig, Gate gate) async {
  rig.server.reply = gate.call;
  await rig.doubleClick(boxT);
  await rig.type('one');
  await rig.commit();
  await rig.doubleClick(boxT);
  await rig.type('one two');
  await rig.commit();
}

void main() {
  typingTest('a text box shows text that waits for an earlier save', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);

    expect(rig.openText, isNull);
    expect(_log(rig), ['edit T "one"']);
    expect(_boxText(rig), 'one two');

    // The first save is echoed to everyone, this board included, before its reply.
    rig.server.fixture.events.add(
      const api.CanvasObjectEdited(
        channelId: 'c1',
        seq: 4,
        opId: 'echo',
        objectId: 'T',
        props: {'text': 'one', 'size': 'medium', 'color': 'ink'},
      ),
    );
    await rig.settle();
    expect(_boxText(rig), 'one two');
  });

  typingTest('a note shows text that waits for an earlier save', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.type('one two');
    await rig.doubleClick(noteY);

    expect(_log(rig), ['edit X "one"']);
    expect(rig.document.noteTextOf('X'), 'one two');
  });

  typingTest('a new text box takes a size at once while it is being placed', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(emptyBoard);
    await rig.type('box');
    await rig.commit();
    final id = rig.server.sent.single.id;
    await rig.click(emptyBoard + const Offset(20, 12));
    await rig.settle();

    await rig.tester.tap(find.text('L'));
    await rig.settle();

    expect(_log(rig), ['place new "box"']);
    expect(rig.document.textBoxOf(id)?.size, 'large');

    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();
    expect(rig.server.propsOf(id)?['size'], 'large');
  });

  typingTest('undo of a text box goes back one saved text at a time', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();
    expect(_log(rig), ['edit T "one"', 'edit T "one two"']);

    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.textOf('T'), 'one');
    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.textOf('T'), 'tt');
    expect(rig.ops.canUndo, isFalse);
  });

  typingTest('refused waiting text leaves the board at what was saved', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    gate.answer(201);
    await rig.settle();
    gate.answer(409);
    await rig.settle();

    expect(rig.openText, 'one two');
    expect(_boxText(rig), 'one');

    await rig.escape();
    expect(_boxText(rig), 'one');
    rig.server.reply = null;
    await rig.ops.undo();
    await rig.settle();
    expect(_boxText(rig), 'tt');
  });

  typingTest('two refusals in a row leave the board as it was', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    gate.answer(409);
    await rig.settle();
    gate.answer(409);
    await rig.settle();

    expect(rig.openText, 'one two');
    expect(_boxText(rig), 'tt');
    expect(rig.ops.canUndo, isFalse);
  });

  typingTest('Escape takes waiting text off the board again', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    await rig.doubleClick(boxT);
    expect(rig.openText, 'one two');

    await rig.escape();
    expect(_boxText(rig), 'one');

    gate.answer(409);
    await rig.settle();
    expect(rig.openText, isNull);
    expect(_boxText(rig), 'tt');
  });

  typingTest('text refused on a new box that had landed is kept', (
    rig,
    gate,
  ) async {
    rig.server.reply = (_) => 409;
    await rig.newNote(emptyBoard);
    await rig.type('one');
    await rig.commit();
    await rig.settle();
    final id = rig.server.sent.single.id;
    rig.server.landUnheard(id, 'one');
    rig.server.reply = (request) => request.kind == 'edit' ? 409 : 201;

    await rig.type('one more');
    await rig.commit();
    await rig.settle();

    expect(rig.openText, 'one more');
    expect(rig.document.noteTextOf(id), 'one');
  });

  typingTest('deleting a text box drops the text waiting for it', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    await rig.delete(boxT);
    expect(rig.server.textOf('T'), isNull);

    gate.answer(201);
    await rig.settle();

    expect(rig.openText, isNull);
    expect(_log(rig), ['edit T "one"']);
  });

  typingTest('deleting a text box drops text that is refused after it', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(boxT);
    await rig.type('one');
    await rig.commit();
    await rig.delete(boxT);

    gate.answer(409);
    await rig.settle();

    expect(rig.openText, isNull);
  });

  for (final status in [201, 409]) {
    typingTest('a new box deleted while it is placed stays gone ($status)', (
      rig,
      gate,
    ) async {
      rig.server.reply = gate.call;
      await rig.doubleClick(emptyBoard);
      await rig.type('box');
      await rig.commit();
      await rig.delete(emptyBoard + const Offset(20, 12));
      expect(rig.document.textBoxOf(rig.server.sent.single.id), isNull);

      gate.answer(status);
      await rig.settle();

      expect(rig.openText, isNull);
      expect(rig.server.texts, ['xx', 'yy', 'tt']);
    });
  }

  typingTest('clearing the board takes the text on its way with it', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    await rig.clear();
    expect(rig.server.texts, ['xx', 'yy', 'tt']);

    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();
    expect(rig.openText, isNull);
    expect(rig.server.texts, isEmpty);

    await rig.ops.undo();
    expect(rig.server.texts, ['xx', 'yy', 'one two']);
  });

  typingTest('a delete the server refuses gives the waiting text back', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    rig.server.purgeReply = () async => 403;
    await rig.delete(boxT);
    await rig.settle();

    expect(find.text('That could not be deleted.'), findsOneWidget);
    expect(rig.openText, 'one two');

    rig.server.reply = null;
    gate.answer(201);
    await rig.settle();
    await rig.commit();
    expect(rig.server.textOf('T'), 'one two');
  });

  typingTest(
    'a refused delete gives the text back when the board cannot be read',
    (rig, gate) async {
      await _twoEditsOfT(rig, gate);
      rig.server.purgeReply = () async => 403;
      // The board cannot be read again either, so the box stays missing here.
      rig.server.fixture.viewportStatus = 500;
      await rig.delete(boxT);
      await rig.settle();

      expect(rig.openText, 'one two');
      rig.server.fixture.viewportStatus = 200;
    },
  );

  typingTest('text of a box someone else removed still comes back', (
    rig,
    gate,
  ) async {
    await _twoEditsOfT(rig, gate);
    rig.server.remove('T');
    await rig.settle();

    gate.answer(201);
    await rig.settle();

    expect(rig.openText, 'one two');
  });

  typingTest('a new note refused twice leaves the keyboard in the chat box', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newNote(emptyBoard);
    await rig.type('A');
    await rig.commit();
    await rig.tool('Pan');
    await rig.doubleClick(emptyBoard);
    await rig.type('AB');
    await rig.tester.tap(chat);
    await rig.settle();
    await rig.tester.enterText(chat, 'hello');

    gate.answer(409);
    await rig.settle();
    expect(rig.chatHasKeyboard, isTrue);
    gate.answer(409);
    await rig.settle();

    expect(rig.chatHasKeyboard, isTrue);
    expect(rig.openText, isNull);
    rig.chatFocus.unfocus();
    await rig.settle();
    expect(rig.openText, 'AB');
  });

  typingTest('a note placed anew after its copy was deleted reports nothing', (
    rig,
    gate,
  ) async {
    rig.server.reply = (_) => 409;
    await rig.newNote(emptyBoard);
    await rig.type('one');
    await rig.commit();
    await rig.settle();
    expect(rig.openText, 'one');
    // The first try had landed after all, and someone deleted it since.
    rig.server.reply = null;
    final first = rig.server.sent.single.id;
    rig.server
      ..landUnheard(first, 'one')
      ..erase(first);
    rig.container.read(rig.engine.notifier).reportError(null);

    await rig.commit();
    await rig.settle();

    expect(rig.server.texts, ['xx', 'yy', 'tt', 'one']);
    expect(rig.document.isAlive(first), isFalse);
    expect(rig.container.read(rig.engine).error, isNull);
    expect(rig.openText, isNull);
  });

  typingTest('a note gives back the height of text typed and taken back', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.type(List.filled(30, 'line').join('\n'));
    expect(rig.document.objectBounds('X')!.h, greaterThan(300));
    await rig.type('one');

    gate.answer(201);
    await rig.settle();

    expect(rig.openText, isNull);
    expect(rig.document.objectBounds('X')!.h, 160);
    expect(_heightOnServer(rig, 'X'), 160);
  });

  typingTest('a note typed on since its save still gets the height it needs', (
    rig,
    gate,
  ) async {
    final tall = List.filled(12, 'line').join('\n');
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type(tall);
    await rig.commit();
    await rig.type(List.filled(30, 'line').join('\n'));
    final open = rig.document.objectBounds('X')!.h;

    gate.answer(201);
    await rig.settle();
    expect(rig.document.objectBounds('X')!.h, open);
    final saved = _heightOnServer(rig, 'X');
    expect(saved, inExclusiveRange(160, open));

    await rig.escape();
    expect(rig.document.objectBounds('X')!.h, saved);
    expect(rig.document.noteTextOf('X'), tall);
  });

  typingTest('of two texts that wait the one typed last opens first', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(emptyBoard);
    await rig.type('one');
    await rig.commit();
    await rig.doubleClick(boxT);
    await rig.type('two');
    await rig.commit();
    await rig.tester.tap(chat);
    await rig.settle();
    while (!gate.isEmpty) {
      gate.answer(403);
      await rig.settle();
    }

    rig.chatFocus.unfocus();
    await rig.settle();
    expect(rig.openText, 'two');
    await rig.escape();
    expect(rig.openText, 'one');
  });

  for (final (kind, open) in [
    ('text box', (TypingRig rig) => rig.doubleClick(emptyBoard)),
    ('note', (TypingRig rig) => rig.newNote(emptyBoard)),
  ]) {
    typingTest('a $kind refused during a press on the chat box waits', (
      rig,
      gate,
    ) async {
      rig.server.reply = gate.call;
      await open(rig);
      await rig.type('one');
      await rig.commit();
      await rig.tool('Pan');
      await rig.doubleClick(emptyBoard + const Offset(20, 12));
      await rig.type('one two');

      final press = await rig.tester.startGesture(rig.tester.getCenter(chat));
      // A note is sent by the press itself, behind the first.
      while (!gate.isEmpty) {
        gate.answer(403);
        await rig.settle();
      }
      await press.up();
      await rig.settle();

      expect(rig.chatHasKeyboard, isTrue);
      expect(rig.openText, isNull);
      rig.chatFocus.unfocus();
      await rig.settle();
      expect(rig.openText, 'one two');
    });
  }
}
