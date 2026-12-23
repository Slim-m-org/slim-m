// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One person typing at random over a real pane, and what they are owed: everything they finished typing is on the server once, in the object it was typed in, or they were told it is gone.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_typing_editor.dart';
import 'canvas_typing_fuzz_rules.dart';
import 'canvas_typing_network.dart';
import 'canvas_typing_support.dart';

class TypingModel {
  TypingModel(this.rig, this.seed) : random = Random(seed) {
    rig.server
      ..reply = network.receive
      ..answered = network.reply;
  }

  final TypingRig rig;
  late final _rules = TypingRules(this);
  late final clears = TypingClears(this);
  late final _editor = TypingEditor(this);
  final int seed;
  late final slots = TypingSlots(rig);
  final network = TypingNetwork();
  final Random random;
  late final steps = <String>['seed $seed'];

  /// What the canvas told the person.
  final messages = <String>{};

  /// What the editor is on, and what was typed there since it opened.
  TypingSlot? current;
  String? typed;
  bool paneOpen = true;
  bool chatting = false;
  bool undoing = false;
  late Offset _last = typingSpots[random.nextInt(typingSpots.length)];
  int _words = 0;

  /// What a full undo goes back to, or null when the undo stack cannot get there.
  Map<String, String>? undoneTexts = {'X': 'xx', 'Y': 'yy', 'T': 'tt'};
  bool cleared = false;

  String get story => steps.join(', ');

  /// The person is done with what is open: something else opens, it is committed, or the pane closes.
  void _finished() {
    final slot = current;
    final text = typed;
    typed = null;
    if (slot == null || text == null || text.isEmpty) return;
    slot
      ..latest = text
      ..owed = slot.removed
      ..loose = undoing;
  }

  /// How often each step is taken while nothing, or an editor, is open.
  late final _idle = TypingMix(
    random,
    {
      _open: 24,
      _answer: 20,
      _chat: 4,
      _remove: 4,
      _delete: 4,
      _clear: 4,
      _tick: 5,
      _close: 2,
      _undo: 6,
      _redo: 3,
      _wait: 3,
      _outage: 3,
      _frames: 3,
      _reset: 1,
    },
    always: {_open, _answer},
  );
  late final _editing = TypingMix(
    random,
    {
      _type: 26,
      _commit: 20,
      _answer: 16,
      _open: 12,
      _escape: 4,
      _chat: 4,
      _remove: 6,
      _tick: 4,
      _close: 2,
      _wait: 3,
      _outage: 2,
      _frames: 3,
      _reset: 1,
    },
    always: {_type, _commit, _answer},
  );

  Future<void> step() {
    if (!paneOpen) return random.nextInt(10) < 6 ? _reopen() : _answer();
    return (rig.openText == null ? _idle : _editing).pick(random)();
  }

  Future<void> _open() async {
    // Often where it last was, since text only piles up on an object typed into again.
    final at = _last = random.nextInt(3) > 0
        ? _last
        : typingSpots[random.nextInt(typingSpots.length)];
    final note = random.nextBool() && at.dx > 650;
    steps.add('${note ? 'new note' : 'open'} ${at.dx.toInt()}');
    _finished();
    chatting = false;
    if (note) return rig.newNote(at);
    // A text box hangs from the point it was placed at, so its own corner misses it.
    final inside = at + const Offset(20, 12);
    final box = hitTestTopmost(rig.document, inside) != null;
    await rig.doubleClick(box ? inside : at);
  }

  Future<void> _type() async {
    final empty = random.nextInt(12) == 0;
    final word = 'word${++_words}';
    final box = noteField.evaluate().isEmpty;
    final text = empty ? '' : '${box ? '' : '- [ ] '}$word';
    steps.add('type "$text"');
    final slot = current!;
    chatting = false;
    // Emptying a field throws away what it showed, which may never have been sent.
    empty ? slot.loose = true : slots.owner[word] = slot;
    typed = text;
    await rig.type(text);
  }

  Future<void> _commit() async {
    if (chatting) return;
    steps.add('commit');
    _finished();
    await rig.commit();
  }

  Future<void> _escape() async {
    if (chatting) return;
    steps.add('escape');
    current!
      ..loose = true
      ..owed = false;
    typed = null;
    await rig.escape();
  }

  Future<void> _chat() async {
    steps.add('chat');
    _finished();
    await rig.tester.tap(chat);
    await rig.tester.enterText(chat, 'hello');
    await rig.settle();
    chatting = true;
  }

  /// Someone else erases or deletes an object, most often one whose text is still on its way.
  Future<void> _remove() async {
    final landed = [
      for (final slot in slots.waiting.isEmpty ? slots : slots.waiting)
        if (rig.server.textOf(slot.id ?? '') != null) slot,
    ];
    if (landed.isEmpty) return;
    final slot = slots.pick(random, from: landed);
    final erase = random.nextBool();
    steps.add('${erase ? 'erase' : 'remove'} ${slot.name}');
    undoneTexts = null;
    if (current == slot) _finished();
    slot
      ..owed = !slot.loose && !slots.isSaved(slot)
      ..removed = true;
    // One tried again as this happens places it once more.
    if (network.held.any((h) => !h.stored && h.request.id == slot.id)) {
      slot.loose = true;
    }
    erase ? rig.server.erase(slot.id!) : rig.server.remove(slot.id!);
    await rig.settle();
  }

  /// The person takes [slot] off the board themselves.
  void drop(TypingSlot slot) {
    slot
      ..dropped = true
      ..owed = false;
  }

  Future<void> see(Future<void> change) async =>
      expect(await rig.ends(change), isTrue, reason: 'no end to it: $story');

  Future<void> _delete() async {
    final slot = slots.pick(random, from: slots.waiting);
    final id = slot.id;
    if (rig.openText != null || id == null || !rig.document.isAlive(id)) return;
    final lost = random.nextInt(3) == 0;
    steps.add('delete ${slot.name}${lost ? ', its reply lost' : ''}');
    final held = rig.server.textOf(id);
    var tries = 0;
    rig.server.purgeAnswered = () => !lost || tries++ > 0;
    // Undone, it comes back as another object, so the steps before the delete have nothing to change.
    undoneTexts = null;
    drop(slot);
    await see(rig.ops.deleteObjects([id]));
    final quiet = slots.waiting.isEmpty && network.isEmpty && !undoing;
    if (held != null && quiet && random.nextBool()) {
      await _undelete(slot, held);
    }
  }

  /// An undo right after a delete brings back what the board had, under an id of its own.
  Future<void> _undelete(TypingSlot slot, String held) async {
    steps.add('undo the delete');
    slots.changing();
    network.open = true;
    await see(rig.ops.undo());
    network.open = false;
    final back = rig.server.textsById.entries.where(
      (o) => slots.ownerOf(o.value) == slot,
    );
    expect(back, hasLength(1), reason: '"$held" is not back: $story');
    slot
      ..id = back.single.key
      ..latest = back.single.value
      ..loose = true
      ..dropped = slot.removed = false;
  }

  /// Clears the board, which waits for what is on its way like an undo does.
  Future<void> _clear() async {
    if (rig.openText != null || undoing) return;
    steps.add('clear');
    _finished();
    chatting = false;
    cleared = true;
    await rig.clear();
  }

  Future<void> _tick() async {
    final slot = slots.pick(random);
    final id = slot.id ?? '';
    final before = rig.document.noteTextOf(id);
    if (slot == current || before == null || !before.startsWith('- [')) return;
    steps.add('tick ${slot.name}');
    _finished();
    chatting = false;
    await rig.tick(id);
    final ticked = before.startsWith('- [ ]')
        ? before.replaceFirst('[ ]', '[x]')
        : before.replaceFirst('[x]', '[ ]');
    final shown = rig.document.noteTextOf(id);
    // Another note may lie over it.
    if (shown == ticked && slot.latest == before) slot.latest = ticked;
  }

  Future<void> _undo() => _history('undo', rig.ops.canUndo, rig.ops.undo);
  Future<void> _redo() => _history('redo', rig.ops.canRedo, rig.ops.redo);

  Future<void> _history(
    String name,
    bool can,
    Future<void> Function() run,
  ) async {
    if (undoing || !can || typed != null) return;
    steps.add(name);
    undoing = true;
    for (final slot in slots) {
      final waits = rig.server.textOf(slot.id ?? '') != slot.latest;
      slot.loose = slot.loose || waits;
    }
    slots.changing();
    unawaited(run().whenComplete(clears.undone));
    await rig.settle();
  }

  Future<void> _close() async {
    if (undoing) return;
    steps.add('close pane');
    _finished();
    paneOpen = chatting = false;
    await rig.close();
  }

  Future<void> _reopen() async {
    steps.add('open pane');
    paneOpen = true;
    // What lands from before belongs to a history that went with the old pane.
    final quiet =
        !undoing &&
        network.isEmpty &&
        slots.waiting.isEmpty &&
        slots.outbox.refused.isEmpty;
    undoneTexts = quiet ? rig.server.textsById : null;
    cleared = false;
    _sentBefore = slots.waiting.isNotEmpty;
    rig.server
      ..holdsFrames = false
      ..deliver();
    await rig.open();
    await rig.settle();
  }

  Future<void> _wait() => _pass(const Duration(seconds: 1));

  Future<void> _pass(Duration time) async {
    steps.add('wait ${time.inSeconds} s');
    chatting = chatting && rig.chatHasKeyboard;
    await rig.tester.pump(time);
    await rig.settle();
  }

  /// The server is away for longer than any request is tried again.
  Future<void> _outage() async {
    network.down = true;
    while (!network.isEmpty) {
      network.answer(503, 0);
    }
    // A change that landed is refused here all the same, with no step to undo it.
    undoneTexts = null;
    await _pass(const Duration(seconds: 12));
    network.down = false;
    steps.add('server back');
  }

  /// Whether text sent by an earlier pane is still on its way.
  bool _sentBefore = false;

  Future<void> _frames() async {
    // A new pane learns of what the last one sent from these alone.
    _sentBefore = _sentBefore && slots.waiting.isNotEmpty;
    if (_sentBefore) return;
    final hold = rig.server.holdsFrames = !rig.server.holdsFrames;
    steps.add(hold ? 'hold frames' : 'deliver frames');
    if (!hold) rig.server.deliver();
    await rig.settle();
  }

  Future<void> _reset() async {
    steps.add('board starts over');
    final emptied = typed == '' ? current : null;
    _finished();
    await rig.hardReset();
    if (emptied != null && rig.openText == '') typed = '';
  }

  Future<void> _answer() async {
    if (network.isEmpty) return paneOpen ? _open() : _reopen();
    final at = random.nextInt(network.held.length);
    final (:request, :stored, verdict: _) = network.held[at];
    final roll = random.nextInt(100);
    final status = switch (roll) {
      < 65 => 201,
      < 85 when !stored => 409,
      < 92 when !stored => 503,
      _ => TypingServer.unheard,
    };
    final eraseLanded = !stored && status == 201 && random.nextInt(8) == 0;
    steps.add(
      '${stored ? 'reply' : 'receive'} $status $request'
      '${eraseLanded ? ', erased as it lands' : ''}',
    );
    rig.server.landed = !eraseLanded
        ? null
        : (request) {
            final slot = slots.ownerOf(request.text)!;
            undoneTexts = null;
            slot
              ..owed =
                  !slot.loose && wordOf(slot.latest!) != wordOf(request.text!)
              ..removed = true;
            rig.server.erase(request.id);
          };
    network.answer(status, at);
    await rig.settle();
    rig.server.landed = null;
  }

  /// Checks every rule that holds at any moment, and notes which editor is open now.
  Future<void> check() async {
    expect(rig.tester.takeException(), isNull, reason: story);
    if (paneOpen) {
      if (rig.container.read(rig.engine).error case final said?) {
        messages.add(said);
      }
    }
    _rules.checkRequests();
    slots.checkChanged(running: undoing);
    await clears.check();
    // An undo places a deleted object again beside what is typed.
    expect(
      network.crowded && !slots.changed,
      isFalse,
      reason: 'two at once: $story',
    );
    if (paneOpen) _rules.checkWaiting(slots.outbox.queued);
    if (chatting) {
      expect(rig.chatHasKeyboard, isTrue, reason: 'keyboard: $story');
    }
    _editor.check();
  }

  /// The server recovers and the person commits whatever is or comes back open.
  Future<void> finish() async {
    steps.add('finish');
    network.open = true;
    rig.server.holdsFrames = false;
    rig.server.deliver();
    if (!paneOpen) await _reopen();
    var quiet = false;
    for (var i = 0; i < 40; i++) {
      await check();
      if (!network.isEmpty) {
        network.answer(201, 0);
      } else if (rig.openText != null) {
        _finished();
        await rig.tester.showKeyboard(typing);
        await rig.commit();
        chatting = false;
      } else if (chatting) {
        FocusManager.instance.primaryFocus?.unfocus();
        chatting = false;
      } else if (undoing ||
          slots.waiting.isNotEmpty ||
          rig.container.read(rig.engine).loading) {
        await rig.tester.pump(const Duration(seconds: 12));
      } else if (quiet) {
        break;
      } else {
        // An editor that starts over with its board is back a frame later.
        quiet = true;
      }
      await rig.settle();
    }
    await check();
    expect(rig.openText, isNull, reason: 'still open: $story');
    await _rules.checkBoard();
    // A clear may have waited until now for a last try.
    await check();
    slots.forEach(_rules.checkSlot);
    await _rules.checkHistory();
  }
}
