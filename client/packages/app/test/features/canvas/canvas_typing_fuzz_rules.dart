// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What has to hold of random typing: of each request as it is sent, and of the board and the server once everything is answered.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_typed_text.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/canvas_fuzz_model.dart' show FuzzOp;
import 'canvas_typing_fuzz_model.dart';
import 'canvas_typing_network.dart';
import 'canvas_typing_support.dart';

class TypingRules {
  TypingRules(this.model);

  final TypingModel model;
  TypingRig get rig => model.rig;

  final _requests = <String>{};

  /// Every text the server stored so far.
  final _stored = <String>{'xx', 'yy', 'tt'};
  int _seen = 0;
  int _saved = 0;

  void checkRequests() {
    for (; _seen < rig.server.sent.length; _seen++) {
      _checkSent(rig.server.sent[_seen]);
    }
    for (; _saved < rig.server.saved.length; _saved++) {
      _stored.add(rig.server.saved[_saved]!);
    }
  }

  void _checkSent(SentText sent) {
    if (!_requests.add('${sent.requestId} ${sent.text}')) return;
    final slot = model.slots.ownerOf(sent.text);
    expect(slot, isNotNull, reason: '$sent was never typed: ${model.story}');
    final removed = slot?.removed ?? false;
    // The server takes an edit of an erased object and changes nothing.
    if (sent.kind == 'edit' && rig.server.textOf(sent.id) == null) return;
    // An undo brings back the object a text was in before it was placed anew.
    final back =
        slot!.earlier.contains(sent.id) &&
        rig.server.textOf(slot.id ?? '') == null;
    final moved = (sent.kind == 'place' || back) && sent.id != slot.id;
    final gone = !(rig.server.model.objects[slot.id]?.live ?? true);
    if (moved &&
        (slot.id == null ||
            slot.removed ||
            gone ||
            model.slots.changed ||
            back)) {
      slot
        ..earlier.add(slot.id ?? '')
        ..id = sent.id
        ..removed = false;
    }
    expect(
      sent.id,
      slot.id,
      reason: '$sent, typed in ${slot.name}: ${model.story}',
    );
    if (model.slots.changed) return;
    expect(slot.dropped, isFalse, reason: '$sent was deleted: ${model.story}');
    final held = rig.server.textOf(sent.id);
    // Someone else took it, so the person who typed it may save it anew; ticking twice goes back to an earlier text.
    final again = !removed && _stored.contains(sent.text) && held != sent.text;
    expect(
      sent.text != slot.latest && again && !slot.loose,
      isFalse,
      reason: '$sent over "$held" was already saved: ${model.story}',
    );
  }

  /// Text waiting for an earlier request is on the board already.
  void checkWaiting(Iterable<({String key, CanvasTyped text})> queued) {
    for (final (:key, :text) in queued) {
      expect(
        rig.shown(key),
        anyOf(isNull, text.text),
        reason: 'waiting: ${model.story}',
      );
    }
  }

  /// The board and the server hold the same objects.
  Future<void> checkBoard() async {
    // What comes back out of view is read once it is looked at.
    rig.document.setCamera(const Camera());
    await rig.tester.pump(const Duration(seconds: 12));
    await rig.settle();
    final server = {
      for (final o in rig.server.objects)
        o.id: ('${o.props['text']}', o.x, o.y, o.w, o.h),
    };
    final board = {
      for (final (:id, seq: _, box: _) in rig.document.liveObjects())
        id: switch (rig.document.objectBounds(id)!) {
          (:final x, :final y, :final w, :final h) => (
            '${rig.shown(id)}',
            x,
            y,
            w,
            h,
          ),
        },
    };
    expect(
      board,
      server,
      reason: 'the board is not the server\'s: ${model.story}',
    );
    final words = [for (final text in rig.server.texts) wordOf(text)];
    expect(
      words.toSet(),
      hasLength(words.length),
      reason: 'twice: ${model.story}',
    );
  }

  void checkSlot(TypingSlot slot) {
    final latest = slot.latest;
    if (latest == null) return;
    final held = rig.server.textOf(slot.id ?? '');
    if (slot.dropped) {
      return expect(
        held,
        isNull,
        reason: '${slot.name} is back: ${model.story}',
      );
    }
    // An emptied draft that starts over with its board is one object still.
    if (held != null) {
      expect(model.slots.ownerOf(held)?.id, slot.id, reason: model.story);
    }
    if (slot.loose) return;
    if (slot.removed && !slot.owed) return;
    expect(held, slot.newest, reason: '${slot.name}: ${model.story}');
  }

  /// Undoing everything goes back to where the pane opened, and redoing it returns.
  Future<void> checkHistory() async {
    final start = model.undoneTexts;
    final end = {...rig.server.texts};
    if (rig.ops.canRedo) model.steps.add('(redo left)');
    var undone = 0;
    for (; rig.ops.canUndo && undone < 40; undone++) {
      await model.see(rig.ops.undo());
    }
    model.steps.add('undo x$undone');
    await checkBoard();
    if (start != null && undone < 32) {
      expect(rig.server.textsById, start, reason: 'undo: ${model.story}');
    }
    if (model.cleared || undone >= 32) return;
    for (var i = 0; rig.ops.canRedo && i < undone; i++) {
      await model.see(rig.ops.redo());
    }
    model.steps.add('redo');
    await checkBoard();
    if (start != null) {
      expect({...rig.server.texts}, end, reason: 'redo: ${model.story}');
    }
  }
}

/// Notes what a clear took, since those texts are owed no more.
class TypingClears {
  TypingClears(this.model);

  final TypingModel model;
  TypingSlots get slots => model.slots;
  List<FuzzOp> get _ops => model.rig.server.model.ops;

  final _seen = <int>{};

  Future<void> check() async {
    if (model.undoing || _ops.where(_isNew).toList().isEmpty) return;
    // The board hears of it before anything else happens there.
    model.rig.server.deliver();
    for (final slot in slots) {
      final held = model.rig.server.model.objects[slot.id];
      if (held == null || held.live) continue;
      // Saved under the freed id after someone deleted it, and cleared then.
      if (wordOf('${held.props['text']}') == wordOf(slot.latest ?? '')) {
        slot.owed = false;
      }
      if (slot.removed) continue;
      // Text not saved when the board was cleared is still the person's.
      final unsaved =
          (slot == model.current && model.typed != null) ||
          slots.ownerOf(model.rig.openText) == slot ||
          slots.outbox.onItsWay(slot.id!) != null ||
          slots.outbox.refused.any((r) => r.key == slot.id);
      if (unsaved) model.undoneTexts = null;
      unsaved ? slot.removed = true : model.drop(slot);
    }
    // The next step works on the board as it is now, not as it is about to be.
    await model.rig.settle();
  }

  /// The person erases nothing here, so what they remove outside an undo is what a clear waited for.
  bool _isNew(FuzzOp op) =>
      (op.kind == 'clear' || _isOwnRemove(op)) && _seen.add(op.seq);
  bool _isOwnRemove(FuzzOp op) => op.kind == 'remove' && op.actor == 'me';

  /// An undo or a redo is through; what it removed is no clear.
  void undone() {
    model.undoing = false;
    _seen.addAll([
      for (final op in _ops)
        if (_isOwnRemove(op)) op.seq,
    ]);
  }
}
