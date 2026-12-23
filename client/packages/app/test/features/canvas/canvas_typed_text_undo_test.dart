// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Undo and redo beside text on its way: presses while one waits are one press, and a step whose object is gone is dropped.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_typing_support.dart';

Future<void> _draw(TypingRig rig, String id) async {
  rig.server.model.place('me', id, 'shape', 900, 300, 100, 80, {
    'shape': 'rect',
  });
  await rig.settle();
  rig.ops.recordDraw([id]);
}

void main() {
  typingTest('undo pressed three times while text waits goes back once', (
    rig,
    gate,
  ) async {
    for (final word in ['a', 'b', 'c']) {
      await rig.doubleClick(noteX);
      await rig.type(word);
      await rig.commit();
    }
    rig.server.reply = gate.call;
    await rig.doubleClick(noteX);
    await rig.type('d');
    await rig.commit();
    for (var i = 0; i < 3; i++) {
      unawaited(rig.ops.undo());
    }
    rig.server.reply = null;
    gate.answer(201);
    await rig.wait();
    expect(rig.server.textOf('X'), 'c');
  });

  typingTest('a redo whose object was deleted for good is dropped', (
    rig,
    _,
  ) async {
    await _draw(rig, 'S');
    await rig.ops.undo();
    await rig.settle();
    rig.server.remove('S');
    await rig.settle();
    await rig.ops.redo();
    await rig.settle();
    expect(rig.ops.canRedo, isFalse);
  });

  typingTest('an edit that landed out of view is there once', (
    rig,
    gate,
  ) async {
    rig.server
      ..answered = ((_) => false)
      ..holdsFrames = true
      ..fixture.opsReset = false;
    await rig.doubleClick(noteX);
    await rig.type('one');
    await rig.commit();
    await rig.wait();
    expect(rig.openText, 'one');
    rig.server
      ..answered = null
      ..reply = gate.call;
    await rig.type('two');
    await rig.type('one');
    await rig.commit();
    rig.server.remove('Y');
    rig.document.setCamera(const Camera(x: 1500, y: 900, zoom: 6));
    await rig.settle();
    gate.answer(201);
    rig.server.reply = null;
    await rig.wait();
    if (rig.openText != null) await rig.commit();
    await rig.wait();
    expect(rig.server.texts, unorderedEquals(['one', 'tt']));
  });
}
