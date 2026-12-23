// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Text typed into notes and text boxes on a slow or refusing server: never lost, never sent twice, never written into another object.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_frame_layer.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_typing_support.dart';

List<String> _log(TypingRig rig) => [for (final s in rig.server.sent) '$s'];

void main() {
  typingTest('text typed on while an edit saves goes to its own note', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.type('one two');
    await rig.doubleClick(noteY);
    await rig.type('for y');
    await rig.commit();
    expect(_log(rig), ['edit X "one"', 'edit Y "for y"']);

    gate.answer(201, id: 'Y');
    await rig.settle();
    gate.answer(201, id: 'X');
    await rig.settle();
    gate.answer(201, id: 'X');
    await rig.settle();

    expect(_log(rig), ['edit X "one"', 'edit Y "for y"', 'edit X "one two"']);
    expect(rig.server.textOf('X'), 'one two');
    expect(rig.server.textOf('Y'), 'for y');
  });

  typingTest('a reply keeps a note open that was typed on since', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.type('one two');

    gate.answer(201);
    await rig.settle();

    expect(rig.openText, 'one two');
    expect(_log(rig), ['edit X "one"']);
  });

  typingTest('clicking the chat box after a new text box keeps it there', (
    rig,
    gate,
  ) async {
    await rig.doubleClick(emptyBoard);
    await rig.type('box');

    await rig.tester.tap(chat);
    await rig.settle();

    expect(rig.chatHasKeyboard, isTrue);
    expect(_log(rig), ['place new "box"']);
  });

  typingTest('a late reply leaves the keyboard in the chat box', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.tester.tap(chat);
    await rig.settle();
    expect(rig.chatHasKeyboard, isTrue);

    gate.answer(201);
    await rig.settle();

    expect(rig.chatHasKeyboard, isTrue);
    expect(rig.openText, isNull);
  });

  typingTest('a late note reply leaves the keyboard in an open text box', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.doubleClick(boxT);
    await rig.type('in the box');

    gate.answer(201);
    await rig.settle();

    expect(rig.openText, 'in the box');
    expect(rig.field?.focusNode.hasFocus, isTrue);
  });

  typingTest('a text box removed in a frame that rebuilds the pane says so', (
    rig,
    gate,
  ) async {
    await rig.doubleClick(boxT);
    await rig.type('half typed');

    rig.document
      ..removeObject('T')
      ..refresh();
    rig.tester.view.physicalSize = const Size(1270, 860);
    await rig.settle();

    expect(
      find.text('That text was removed while you were editing it.'),
      findsOneWidget,
    );
    await rig.newNote(emptyBoard);
    expect(noteField, findsOneWidget);
  });

  typingTest('a hard reset brings the open text box back with its text', (
    rig,
    gate,
  ) async {
    await rig.doubleClick(boxT);
    await rig.type('half typed');

    await rig.hardReset();

    expect(rig.openText, 'half typed');
    await rig.commit();
    expect(_log(rig), ['edit T "half typed"']);
  });

  typingTest('Escape from the style bar keeps the refused box that waits', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(emptyBoard);
    await rig.type('box A');
    await rig.commit();
    await rig.doubleClick(noteX);
    await rig.type('note text');
    gate.answer(409);
    await rig.settle();
    expect(rig.openText, 'note text');

    await rig.tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await rig.tester.pump();
    await rig.escape();

    expect(rig.openText, 'box A');
  });

  typingTest('a second note typed while the first saves is sent on close', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newNote(emptyBoard);
    await rig.type('first');
    await rig.commit();
    await rig.newNote(const Offset(1000, 500));
    await rig.type('second');
    await rig.close();

    gate.answer(201);
    await rig.settle();
    gate.answer(201);
    await rig.settle();

    expect(_log(rig), ['place new "first"', 'place new "second"']);
    expect(rig.server.texts, containsAll(['first', 'second']));
  });

  typingTest('a text box being typed is sent when the pane closes', (
    rig,
    gate,
  ) async {
    await rig.doubleClick(emptyBoard);
    await rig.type('the box');
    await rig.close();

    expect(_log(rig), ['place new "the box"']);
  });

  typingTest('a placed text box being typed is sent when the pane closes', (
    rig,
    gate,
  ) async {
    await rig.doubleClick(boxT);
    await rig.type('longer');
    await rig.close();

    expect(_log(rig), ['edit T "longer"']);
  });

  typingTest('a refused edit of a text box opens it again with the text', (
    rig,
    gate,
  ) async {
    rig.server.reply = (_) => 409;
    await rig.doubleClick(boxT);
    await rig.type('long typed text');
    await rig.commit();
    await rig.settle();

    expect(rig.openText, 'long typed text');
    rig.server.reply = null;
    await rig.commit();
    expect(rig.server.textOf('T'), 'long typed text');
  });

  typingTest('a refused edit of a removed text box comes back as a new one', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(boxT);
    await rig.type('kept');
    await rig.commit();
    rig.server.remove('T');
    rig.document
      ..removeObject('T')
      ..refresh();
    gate.answer(404);
    await rig.settle();
    expect(rig.openText, 'kept');

    rig.server.reply = null;
    await rig.commit();
    expect(_log(rig), ['edit T "kept"', 'place new "kept"']);
  });

  typingTest(
    'a text box locked while it is typed in keeps the text and says so',
    (rig, gate) async {
      await rig.doubleClick(boxT);
      await rig.type('kept');
      rig.server.fixture.events.add(
        const api.CanvasObjectLockChanged(
          channelId: 'c1',
          objectId: 'T',
          locked: true,
        ),
      );
      await rig.settle();
      await rig.commit();
      await rig.settle();

      expect(_log(rig), isEmpty);
      expect(find.text('That text is locked.'), findsOneWidget);
      expect(rig.openText, 'kept');
    },
  );

  typingTest('a note refused after another opened comes back after it', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.doubleClick(noteY);
    await rig.type('gone');
    gate.answer(409);
    await rig.settle();
    expect(rig.openText, 'gone');

    await rig.escape();
    expect(rig.openText, 'one');

    await rig.escape();
    expect(rig.openText, isNull);
    expect(_log(rig), ['edit X "one"']);
    expect(rig.document.noteTextOf('X'), 'xx');
  });

  for (final (name, open) in [
    ('note', (TypingRig rig) => rig.newNote(emptyBoard)),
    ('text box', (TypingRig rig) => rig.doubleClick(emptyBoard)),
  ]) {
    typingTest('a refused new $name waits until the chat box is left', (
      rig,
      gate,
    ) async {
      rig.server.reply = gate.call;
      await open(rig);
      await rig.type('refused');
      await rig.tester.tap(chat);
      await rig.settle();
      await rig.tester.enterText(chat, 'hello');
      gate.answer(409);
      await rig.settle();

      expect(rig.chatHasKeyboard, isTrue);
      expect(rig.openText, isNull);

      FocusManager.instance.primaryFocus!.unfocus();
      await rig.settle();
      expect(rig.openText, 'refused');
    });
  }

  typingTest('a refused note waits for a frame title being typed', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newNote(emptyBoard);
    await rig.type('refused');
    await rig.commit();
    rig.document
      ..applyPlaced(
        const CanvasStrokeInput(
          id: 'f',
          seq: 500,
          zIndex: 1,
          x: 800,
          y: 100,
          w: 200,
          h: 200,
          points: [],
          width: 0,
          colorKey: 'frame',
          kind: CanvasObjectKind.frame,
          text: 'A frame',
          authorId: 'me',
        ),
      )
      ..refresh()
      ..selectedObjectId.value = 'f'
      ..frameTitleEdit.value = 'f';
    await rig.settle();
    expect(find.byKey(canvasFrameTitleFieldKey), findsOneWidget);
    gate.answer(409);
    await rig.settle();
    expect(rig.openText, isNull);

    await rig.escape();
    expect(rig.openText, 'refused');
  });

  typingTest('going back to the old text while an edit saves is sent too', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.type('xx');
    await rig.commit();
    gate.answer(201);
    await rig.settle();
    gate.answer(201);
    await rig.settle();

    expect(_log(rig), ['edit X "one"', 'edit X "xx"']);
    expect(rig.server.textOf('X'), 'xx');
    expect(rig.openText, isNull);
  });

  typingTest('text queued behind an edit is sent after the pane is closed', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.type('one two');
    await rig.close();
    gate.answer(201);
    await rig.settle();
    gate.answer(201);
    await rig.settle();

    expect(_log(rig), ['edit X "one"', 'edit X "one two"']);
  });

  typingTest('text refused after the pane closed is there when it opens', (
    rig,
    gate,
  ) async {
    rig.server.reply = (_) => 409;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.close();
    expect(_log(rig), ['edit X "one"']);

    await rig.open();
    await rig.settle();

    expect(rig.openText, 'one');
    expect(find.text('That text is not saved yet.'), findsOneWidget);
  });

  typingTest('signing out sends nothing that was still waiting', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newNote(emptyBoard);
    await rig.type('first');
    await rig.commit();
    await rig.newNote(const Offset(1000, 500));
    await rig.type('second');
    await rig.commit();
    rig.container.read(sessionProvider).set(null);
    gate.answer(201);
    await rig.settle();

    expect(_log(rig), ['place new "first"']);
    await rig.close();
    expect(_log(rig), ['place new "first"']);
  });

  typingTest('a new note whose reply was lost is not placed twice', (
    rig,
    gate,
  ) async {
    rig.server.reply = (_) => 409;
    await rig.newNote(emptyBoard);
    await rig.type('one');
    await rig.commit();
    await rig.settle();
    // The first try had landed; only its answer was lost.
    rig.server.reply = null;
    final id = rig.server.sent.single.id;
    rig.server.fixture.objects = [
      ...rig.server.fixture.objects,
      {
        ...rig.server.fixture.objects.first,
        'id': id,
        'props': {'text': 'one'},
      },
    ];
    await rig.type('one more');
    await rig.commit();
    await rig.settle();

    expect(rig.server.textOf(id), 'one more');
    expect(rig.server.fixture.objects, hasLength(4));
  });

  typingTest('undo goes back one saved text at a time', (rig, gate) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.type('one two');
    await rig.commit();
    gate.answer(201);
    await rig.settle();
    gate.answer(201);
    await rig.settle();
    rig.server.reply = null;
    final ops = rig.container.read(canvasEngineProvider('c1').notifier).ops;

    await ops.undo();
    await rig.settle();
    expect(rig.server.textOf('X'), 'one');
    await ops.undo();
    await rig.settle();
    expect(rig.server.textOf('X'), 'xx');
  });

  typingTest('a refused edit leaves nothing to undo', (rig, gate) async {
    rig.server.reply = (_) => 409;
    await rig.doubleClick(boxT);
    await rig.type('refused');
    await rig.commit();

    expect(
      rig.container.read(canvasEngineProvider('c1').notifier).ops.canUndo,
      isFalse,
    );
    expect(rig.document.textBoxOf('T')?.text, 'tt');
  });
}
