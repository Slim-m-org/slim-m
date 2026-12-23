// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Deletes of typed objects, and their undo, while a placement, an undo or the delete itself goes without its reply.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_typed_text.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';

import 'canvas_typing_support.dart';

const _start = ['xx', 'yy', 'tt'];

void main() {
  typingTest('a box deleted twice under one id comes back with its last text', (
    rig,
    gate,
  ) async {
    rig.server.reply = gate.call;
    await rig.newBox('one');
    final id = rig.server.sent.single.id;
    gate.answer(201);
    await rig.settle();
    await rig.ops.deleteObjects([id]);
    // A try sent long ago lands behind the delete, and is typed in.
    rig.server.landUnheard(id, 'one', like: 'T');
    await rig.settle();
    rig.server.reply = null;
    await rig.ops.editText(id, textProps('two'));
    await rig.ops.deleteObjects([id]);
    expect(rig.server.texts, _start);

    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.texts, [..._start, 'two']);
  });

  for (final (id, at) in [('T', emptyBoard), ('X', noteY)]) {
    typingTest('what is typed in a deleted $id that came back stays', (
      rig,
      _,
    ) async {
      await rig.newBox('zero');
      await rig.ops.deleteObjects([id]);
      final box = rig.server.sent.single.id;
      rig.server
        ..landUnheard(id, 'late', like: id == 'T' ? box : 'Y')
        ..remove(box);
      await rig.settle();
      await rig.doubleClick(at);
      expect(rig.openText, 'late');
      await rig.type('one');
      rig.server.remove(id);
      await rig.settle();
      expect(rig.openText, 'one');
      await rig.commit();
      await rig.settle();
      expect(rig.server.texts, contains('one'));
    });
  }

  typingTest('undo of a box deleted once more as it landed places it once', (
    rig,
    _,
  ) async {
    final id = await rig.landUnheard('one');
    await rig.ops.deleteObjects([id]);
    rig.server.answered = null;
    await rig.wait();
    expect(rig.server.purged, [id, id]);

    await rig.ops.undo();
    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.texts, [..._start, 'one']);
  });

  typingTest('a box deleted again as its late try shows it comes back once', (
    rig,
    gate,
  ) async {
    final id = await rig.landUnheard('one');
    await rig.ops.deleteObjects([id]);
    rig.server.answered = (request) async => await gate(request) == 201;
    await rig.tester.pump(const Duration(milliseconds: 300));
    await rig.settle();
    expect(rig.shown(id), 'one');
    await rig.ops.deleteObjects([id]);
    rig.server.answered = null;
    gate.answer(201);
    await rig.wait();
    expect(rig.server.texts, _start);

    while (rig.ops.canUndo) {
      await rig.ops.undo();
      await rig.settle();
    }
    expect(rig.server.texts, [..._start, 'one']);
  });

  typingTest('text open again stays when the copy that had landed is deleted', (
    rig,
    _,
  ) async {
    rig.server
      ..holdsFrames = true
      ..answered = (_) => false;
    await rig.newBox('one');
    await rig.wait();
    expect(rig.openText, 'one');
    final id = rig.server.sent.last.id;
    await rig.type('one and more');
    rig.server
      ..answered = null
      ..holdsFrames = false
      ..deliver();
    await rig.settle();
    await rig.ops.deleteObjects([id]);
    await rig.settle();
    expect(rig.openText, 'one and more');
    await rig.commit();
    await rig.wait();
    expect(rig.server.texts, [..._start, 'one and more']);
  });

  for (final kind in ['box', 'note']) {
    typingTest('a deleted $kind is not typed in while its late try shows it', (
      rig,
      gate,
    ) async {
      if (kind == 'note') {
        rig.server.answered = (_) => false;
        await rig.newNote(emptyBoard);
        await rig.type('one');
        await rig.commit();
        await rig.tool('Pan');
      } else {
        await rig.landUnheard('one');
      }
      final id = rig.server.sent.last.id;
      await rig.ops.deleteObjects([id]);
      rig.server.answered = (request) async => await gate(request) == 201;
      await rig.wait();
      expect(rig.shown(id), 'one');
      await rig.doubleClick(emptyBoard);
      expect(rig.openText, isNull);
      rig.server.answered = null;
      gate.answer(201);
      await rig.wait();
      expect(rig.server.texts, _start);
    });
  }

  typingTest('a delete whose reply was lost can be undone', (rig, _) async {
    await rig.ops.editText('T', textProps('two'));
    var lost = 0;
    rig.server.purgeAnswered = () => lost++ > 0;
    unawaited(rig.ops.deleteObjects(['T']));
    await rig.wait();
    expect(rig.server.purged, ['T', 'T']);
    expect(rig.server.texts, ['xx', 'yy']);

    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.texts, ['xx', 'yy', 'two']);
  });

  typingTest('an object someone else deleted first is not brought back', (
    rig,
    _,
  ) async {
    rig.server.holdsFrames = true;
    rig.server.remove('T');
    await rig.ops.deleteObjects(['T']);
    expect(rig.ops.canUndo, isFalse);
  });

  typingTest('a box whose delete was refused is not deleted as it lands', (
    rig,
    _,
  ) async {
    final id = await rig.landUnheard('one');
    rig.server.purgeReply = () async => 403;
    await rig.ops.deleteObjects([id]);
    await rig.settle();

    rig.server
      ..purgeReply = null
      ..answered = null;
    await rig.wait();
    expect(rig.server.texts, [..._start, 'one']);
  });

  typingTest('an undo id that is spent is not tried again', (rig, _) async {
    await rig.ops.deleteObjects(['T']);
    // It landed unheard, and someone erased what landed.
    rig.server
      ..holdsFrames = true
      ..answered = (request) {
        rig.server.erase(request.id);
        return false;
      };
    unawaited(rig.ops.undo());
    await rig.wait();
    expect(rig.server.texts, ['xx', 'yy']);

    rig.server
      ..answered = null
      ..holdsFrames = false
      ..deliver();
    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.texts, _start);
  });

  typingTest('a box an undo places late stays deleted', (rig, gate) async {
    await rig.ops.deleteObjects(['T']);
    rig.server.answered = (_) => false;
    unawaited(rig.ops.undo());
    await rig.settle();
    rig.server.reply = gate.call;
    await rig.tester.pump(const Duration(milliseconds: 300));
    await rig.settle();
    expect(gate.length, 1, reason: 'tried again');

    await rig.ops.deleteObjects([rig.server.sent.last.id]);
    await rig.ops.deleteObjects(['X']);
    rig.server.answered = null;
    gate.answer(201);
    await rig.wait();
    expect(rig.server.texts, ['yy']);

    rig.server.reply = null;
    while (rig.ops.canUndo) {
      await rig.ops.undo();
      await rig.settle();
    }
    expect(rig.server.texts, unorderedEquals(_start));
  });

  for (final erases in [false, true]) {
    typingTest(
      'a box someone takes away as an undo places it stays away (erases: $erases)',
      (rig, _) async {
        await rig.ops.deleteObjects(['T']);
        rig.server.answered = (_) => false;
        unawaited(rig.ops.undo());
        await rig.settle();
        final placed = rig.server.sent.last.id;
        erases ? rig.server.erase(placed) : rig.server.remove(placed);
        rig.server.answered = null;
        await rig.wait();
        expect(rig.server.texts, ['xx', 'yy']);
        expect(rig.error, 'That could not be undone.');
        await rig.ops.undo();
        await rig.settle();
        expect(rig.server.texts, _start);
      },
    );
  }

  /// A new box deleted before any try of it was stored; the next try stores it.
  Future<void> deletedUnstored(TypingRig rig) async {
    rig.server.reply = (_) => TypingServer.unheard;
    await rig.newBox('one');
    final id = rig.server.sent.single.id;
    unawaited(rig.ops.deleteObjects([id]));
    await rig.settle();
    rig.server.reply = null;
  }

  typingTest('a box that lands after its delete can be undone', (rig, _) async {
    await deletedUnstored(rig);
    await rig.wait();
    expect(rig.server.texts, _start);
    await rig.ops.undo();
    await rig.settle();
    expect(rig.server.texts, [..._start, 'one']);
  });

  typingTest('a box is deleted as it lands once the pane is closed', (
    rig,
    _,
  ) async {
    await deletedUnstored(rig);
    var busy = 2;
    rig.server.purgeReply = () async => busy-- > 0 ? 503 : 200;
    await rig.close();
    await rig.wait();
    expect(rig.server.texts, _start);
    expect(rig.container.read(canvasDeletedIdsProvider), isEmpty);
    await rig.open();
  });

  typingTest('a deleted id is remembered no longer than its text is sent', (
    rig,
    gate,
  ) async {
    final deleted = rig.container.read(canvasDeletedIdsProvider);
    await rig.ops.deleteObjects(['X']);
    rig.server.reply = gate.call;
    await rig.newBox('one');
    await rig.ops.deleteObjects([rig.server.sent.single.id]);
    expect(deleted.keys, [rig.server.sent.single.id]);
    gate.answer(201);
    await rig.settle();
    expect(deleted, isEmpty);
  });
}
