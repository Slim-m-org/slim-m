// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Typed text and the objects taken off the board around it: deleted, erased or cleared, undone, and saved again.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_app/src/providers/toasts.dart';

import 'canvas_typing_support.dart';

const _start = ['xx', 'yy', 'tt'];
final _onBox = emptyBoard + const Offset(20, 12);
const _free = Offset(1000, 600);

/// A box that landed unheard and is typed in again, with its answers back.
Future<String> _openAgain(TypingRig rig) async {
  rig.server.holdsFrames = true;
  final id = await rig.landUnheard('one');
  await rig.outlast();
  expect(rig.openText, 'one');
  rig.server
    ..reply = null
    ..answered = null;
  return id;
}

void main() {
  typingTest('an undo waits for text that is placed anew', (rig, gate) async {
    await _openAgain(rig);
    await rig.ops.clear(rig.server.model.head);
    expect(rig.server.texts, isEmpty);
    // The clear took the box that had landed, so its id is spent.
    rig.server.reply = gate.call;
    await rig.commit();
    unawaited(rig.ops.undo());
    gate.answer(201);
    await rig.settle();
    expect(gate.length, 1, reason: 'placed anew');
    expect(rig.server.texts, isEmpty);
    gate.answer(201);
    await rig.wait();
    expect(rig.server.texts, isEmpty, reason: 'the box was the newest step');
    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.texts, unorderedEquals([..._start, 'one']));
  });

  typingTest('a clear waits for text that is placed anew', (rig, gate) async {
    rig.server.erase(await _openAgain(rig));
    rig.server
      ..holdsFrames = false
      ..deliver()
      ..reply = gate.call;
    await rig.commit();
    await rig.clear();
    gate.answer(201);
    await rig.settle();
    expect(gate.length, 1, reason: 'placed anew');
    gate.answer(201);
    await rig.wait();
    expect(rig.server.texts, isEmpty);
    expect(rig.openText, isNull);
  });

  typingTest('text thrown away while it is saved again is not placed anew', (
    rig,
    gate,
  ) async {
    rig.server.erase(await _openAgain(rig));
    rig.server.reply = gate.call;
    await rig.commit();
    await rig.doubleClick(_onBox);
    await rig.escape();
    gate.answer(201);
    await rig.settle();

    expect(gate.isEmpty, isTrue);
    expect(rig.server.texts, _start);
    expect(rig.openText, isNull);
  });

  for (final (kind, id, at) in [('note', 'X', noteX), ('box', 'T', boxT)]) {
    typingTest('text typed in a $kind that someone erases stays open', (
      rig,
      _,
    ) async {
      await rig.doubleClick(at);
      await rig.type('one');
      rig.server.erase(id);
      await rig.wait();
      expect(rig.error, contains('was removed while you were editing it.'));
      expect(rig.openText, 'one');

      await rig.commit();
      expect(rig.server.texts, contains('one'));
      expect(rig.server.textOf(id), isNull);
    });

    typingTest('a $kind erased while nothing new is typed just closes', (
      rig,
      _,
    ) async {
      await rig.doubleClick(at);
      rig.server.erase(id);
      await rig.wait();
      expect(rig.openText, isNull);
    });

    typingTest('text of a $kind that is still being saved stays open too', (
      rig,
      _,
    ) async {
      rig.server.reply = (_) => TypingServer.unheard;
      await rig.doubleClick(at);
      await rig.type('one');
      await rig.commit();
      if (rig.openText == null) await rig.doubleClick(at);
      rig.server.erase(id);
      await rig.settle();
      rig.server.reply = null;
      await rig.wait();
      expect(rig.openText, 'one');
    });

    typingTest('a $kind deleted by the person takes what is typed along', (
      rig,
      _,
    ) async {
      await rig.doubleClick(at);
      await rig.type('one');
      await rig.ops.deleteObjects([id]);
      await rig.wait();
      expect(rig.openText, isNull);
      expect(rig.server.texts, hasLength(2));
    });
  }

  typingTest('text saved into a note erased during a feed read comes back', (
    rig,
    _,
  ) async {
    rig.server.holdsFrames = true;
    final page = rig.server.feedReply = Completer();
    unawaited(rig.sync.catchUp());
    await rig.settle();
    rig.server.erase('X');
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    rig.server.feedReply = null;
    page.complete();
    await rig.wait();

    expect(rig.shown('X'), isNull);
    expect(rig.openText, 'one');
  });

  typingTest('what is made after a clear was pressed stays', (rig, gate) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(boxT);
    await rig.type('one');
    await rig.commit();
    await rig.newBox('two');
    await rig.clear();
    // Refused later, so it is no part of what the clear waits for.
    rig.server.reply = null;
    await rig.newNote(_free);
    await rig.type('three');
    await rig.commit();
    gate
      ..answer(201, id: 'T')
      ..answer(201);
    await rig.wait();
    expect(rig.server.texts, ['three']);

    // The clear is one step, with the text that was on its way.
    await rig.ops.undo();
    await rig.settle();
    expect(
      rig.server.texts,
      unorderedEquals(['xx', 'yy', 'one', 'two', 'three']),
    );
  });

  typingTest('a new box typed in after a clear was pressed stays', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newBox('one');
    await rig.clear();
    await rig.doubleClick(_onBox);
    await rig.type('two');
    await rig.commit();
    gate.answer(201);
    await rig.settle();
    gate.answer(201);
    await rig.wait();
    expect(rig.server.texts, ['two']);
  });

  for (final (name, scope, left) in [
    ('takes', const api.CanvasClearScope(), <String>[]),
    (
      'of notes leaves',
      const api.CanvasClearScope(kinds: ['note']),
      ['tt', 'one'],
    ),
    (
      'of someone else leaves',
      const api.CanvasClearScope(authorId: 'ann'),
      [..._start, 'one'],
    ),
    ('of my own takes', const api.CanvasClearScope(authorId: 'me'), <String>[]),
  ]) {
    typingTest('a clear $name late text once the canvas is left', (
      rig,
      gate,
    ) async {
      rig.server.reply = gate.call;
      await rig.newBox('one');
      unawaited(rig.ops.clearBoard(rig.sync.fenceHead, scope: scope));
      await rig.settle();
      await rig.close();
      gate.answer(201);
      await rig.wait();
      expect(rig.server.texts, left);
    });
  }

  for (final typed in [null, 'one more']) {
    typingTest(
      'a clear leaves text refused once the canvas is left${typed == null ? '' : ', and what is typed there since'}',
      (rig, gate) async {
        rig.server.reply = gate.call;
        await rig.newBox('one');
        await rig.newNote(_free);
        await rig.type('two');
        await rig.commit();
        unawaited(rig.ops.clearBoard(rig.sync.fenceHead));
        await rig.settle();
        await rig.close();
        gate.answer(409);
        await rig.settle();
        await rig.open();
        expect(rig.openText, 'one');
        if (typed != null) await rig.type(typed);
        await rig.commit();
        while (!gate.isEmpty) {
          gate.answer(201);
          await rig.settle();
        }
        await rig.wait();
        await rig.wait();
        expect(rig.server.texts, [typed ?? 'one']);
      },
    );
  }

  typingTest('text refused while the canvas is left waits after a clear', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newBox('one');
    await rig.newNote(_free);
    await rig.type('two');
    await rig.commit();
    unawaited(rig.ops.clearBoard(rig.sync.fenceHead));
    await rig.settle();
    await rig.close();
    gate.answer(409);
    await rig.settle();
    gate.answer(201);
    await rig.wait();
    expect(rig.server.texts, isEmpty);
    await rig.open();
    expect(rig.openText, 'one');
  });

  typingTest('a clear held up by text on its way says so', (rig, gate) async {
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.clear();
    expect(rig.error, isNull);
    await rig.wait();
    expect(rig.error, 'Clearing the canvas.');
    gate.answer(201);
    await rig.settle();
    expect(rig.error, isNull);
    expect(rig.server.texts, isEmpty);
  });

  typingTest('an undo pressed after a clear waits for the clear', (
    rig,
    gate,
  ) async {
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    rig.server.reply = gate.call;
    await rig.newBox('two');
    await rig.clear();
    unawaited(rig.ops.undo());
    gate.answer(201);
    await rig.settle();
    expect(rig.server.texts, unorderedEquals(['one', 'yy', 'tt', 'two']));
  });

  typingTest('a clear pressed twice over waiting text is undone step by step', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newBox('one');
    await rig.clear();
    await rig.clear();
    unawaited(rig.ops.undo());
    gate.answer(201);
    await rig.settle();
    expect(rig.server.texts, contains('one'));

    while (rig.ops.canUndo) {
      await rig.ops.undo();
      await rig.settle();
    }
    expect(rig.server.texts, unorderedEquals(['xx', 'yy', 'tt']));
  });

  typingTest('a scoped clear leaves late text of another kind', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newBox('one');
    unawaited(
      rig.ops.clearBoard(
        rig.sync.fenceHead,
        scope: const api.CanvasClearScope(kinds: ['note']),
      ),
    );
    await rig.settle();
    gate.answer(201);
    await rig.settle();
    expect(rig.server.texts, ['tt', 'one']);
  });

  typingTest('a box someone else deleted is not placed by a late try', (
    rig,
    _,
  ) async {
    final id = await rig.landUnheard('one');
    rig.server.remove(id);
    await rig.settle();
    rig.server.answered = null;
    await rig.wait();
    expect(rig.server.texts, _start);
    expect(rig.error, 'That was removed while it was being saved.');
    expect(rig.openText, 'one');
  });

  for (final (how, take) in [
    ('erases', (TypingRig rig, String id) => rig.server.erase(id)),
    ('deletes', (TypingRig rig, String id) => rig.server.remove(id)),
  ]) {
    typingTest('text newer than what landed stays when someone $how that', (
      rig,
      gate,
    ) async {
      rig.server.holdsFrames = true;
      final id = await rig.landUnheard('one');
      await rig.wait();
      expect(rig.openText, 'one');
      await rig.type('two');
      rig.server.answered = (request) async => await gate(request) == 201;
      await rig.commit();
      take(rig, id);
      rig.server
        ..holdsFrames = false
        ..deliver();
      await rig.settle();
      rig.server.answered = null;
      gate.answer(201);
      await rig.wait();
      expect(rig.error, 'That was removed while it was being saved.');
      expect(rig.openText, 'two');
      await rig.commit();
      await rig.wait();
      expect(rig.server.texts, [..._start, 'two']);
    });
  }

  typingTest('text refused after its canvas was closed is announced', (
    rig,
    _,
  ) async {
    await rig.outlast();
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.close();
    expect(rig.container.read(toastsProvider), isEmpty);
    // Past the last try, and before the message goes.
    await rig.tester.pump(const Duration(seconds: 9));
    expect(
      rig.container.read(toastsProvider).single.message,
      'Canvas text was not saved. Open the canvas to try again.',
    );
    await rig.open();
    expect(rig.openText, 'one');
    await rig.wait();
  });

  typingTest('text refused on a canvas opened again is not announced', (
    rig,
    _,
  ) async {
    await rig.outlast();
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.close();
    await rig.open();
    await rig.tester.pump(const Duration(seconds: 9));
    expect(rig.container.read(toastsProvider), isEmpty);
    expect(rig.openText, 'one');
    rig.server.reply = null;
  });

  typingTest(
    'newer text refused for a box that turns out to have landed is not dropped',
    (rig, _) async {
      rig.server.holdsFrames = true;
      final id = await rig.landUnheard('one');
      await rig.doubleClick(_onBox);
      await rig.type('two');
      await rig.commit();
      rig.server.reply = (_) => TypingServer.unheard;
      await rig.tester.tap(chat);
      await rig.wait();
      await rig.wait();
      expect(rig.shown(id), isNull);

      rig.server
        ..reply = null
        ..answered = null
        ..holdsFrames = false
        ..deliver();
      await rig.settle();
      expect(rig.shown(id), 'one');
      FocusManager.instance.primaryFocus?.unfocus();
      await rig.settle();
      expect(rig.openText, 'two');
      await rig.commit();
      expect(rig.server.textOf(id), 'two');
    },
  );

  typingTest('text no try of a new box could save comes back in full', (
    rig,
    _,
  ) async {
    final id = await rig.landUnheard('one');
    await rig.doubleClick(_onBox);
    await rig.type('two');
    await rig.close();
    rig.server.reply = (_) => TypingServer.unheard;
    await rig.open();
    await rig.wait();
    await rig.wait();
    expect(rig.server.textOf(id), 'one');
    expect(rig.openText, 'two');
    rig.server
      ..reply = null
      ..answered = null;
    await rig.commit();
    expect(rig.server.textOf(id), 'two');
  });
}
