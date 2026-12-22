// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Random typing over a real pane and a slow, refusing server, checked against a small model: nothing typed is lost, sent twice or written into another object.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fuzz_budget.dart';
import 'canvas_typing_support.dart';

/// One object someone types into, as the person at the keyboard thinks of it.
class _Slot {
  _Slot(this.name, {this.id, this.latest});

  final String name;

  /// The server's id once a request named it.
  String? id;

  /// The newest text the person finished typing here.
  String? latest;

  /// Set by Escape: what was on its way may or may not have landed.
  bool discarded = false;

  /// Deleted by someone else, so its text may go with it, or come back as a new object.
  bool removed = false;
}

class _Model {
  _Model(this.rig, this.gate, int seed) : random = Random(seed) {
    owner = {for (final slot in slots) slot.latest!: slot};
  }

  final TypingRig rig;
  final Gate gate;
  final Random random;
  final steps = <String>[];

  final slots = <_Slot>[
    _Slot('X', id: 'X', latest: 'xx'),
    _Slot('Y', id: 'Y', latest: 'yy'),
    _Slot('T', id: 'T', latest: 'tt'),
  ];

  /// Whose text each word is; every one is typed once.
  late final Map<String, _Slot> owner;
  final accepted = <String>{};

  /// What the editor is on, and what was typed there since it opened.
  _Slot? current;
  String? typed;
  bool paneOpen = true;
  bool chatting = false;
  int _words = 0;
  int _seen = 0;

  static const spots = [
    noteX,
    noteY,
    boxT,
    Offset(700, 500),
    Offset(1000, 500),
    Offset(1000, 300),
  ];

  String get story => steps.join(', ');

  /// The person is done with what is open: something else opens, it is committed, or the pane closes.
  void _finished() {
    if (typed case final text? when text.isNotEmpty) {
      current!
        ..latest = text
        ..discarded = false;
    }
    typed = null;
  }

  Future<void> step() async {
    final open = rig.openText != null;
    final roll = random.nextInt(100);
    if (!paneOpen) {
      if (roll < 60) return _reopen();
      return _answer();
    }
    if (roll < 16) return _open();
    if (roll < 46 && open) return _type();
    if (roll < 60 && open) return _commit();
    if (roll < 64 && open) return _escape();
    if (roll < 74) return _chat();
    if (roll < 76) return _remove();
    if (roll < 79) return _close();
    return _answer();
  }

  Future<void> _open() async {
    final at = spots[random.nextInt(spots.length)];
    final note = random.nextBool() && at.dx > 650;
    steps.add('${note ? 'new note' : 'open'} ${at.dx.toInt()}');
    _finished();
    chatting = false;
    note ? await rig.newNote(at) : await rig.doubleClick(at);
  }

  Future<void> _type() async {
    final text = random.nextInt(12) == 0 ? '' : 'word${++_words}';
    steps.add('type "$text"');
    final slot = current!;
    chatting = false;
    // Emptying a field throws away what it showed, which may never have been sent.
    text.isEmpty ? slot.discarded = true : owner[text] = slot;
    typed = text;
    await rig.type(text);
  }

  Future<void> _commit() async {
    steps.add('commit');
    if (chatting) return;
    _finished();
    await rig.commit();
  }

  Future<void> _escape() async {
    if (chatting) return;
    steps.add('escape');
    current!.discarded = true;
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

  Future<void> _remove() async {
    final slot = slots[random.nextInt(slots.length)];
    final id = slot.id;
    if (id == null || slot.removed || rig.server.textOf(id) == null) return;
    steps.add('remove ${slot.name}');
    slot.removed = true;
    if (current == slot) typed = null;
    rig.server.remove(id);
    await rig.settle();
  }

  Future<void> _close() async {
    steps.add('close pane');
    _finished();
    paneOpen = chatting = false;
    await rig.close();
  }

  Future<void> _reopen() async {
    steps.add('open pane');
    paneOpen = true;
    await rig.open();
    await rig.settle();
  }

  Future<void> _answer() async {
    if (gate.isEmpty) return;
    final status = random.nextInt(3) == 0 ? 409 : 201;
    steps.add('answer $status');
    gate.answer(status, at: random.nextInt(gate.length));
    await rig.settle();
  }

  /// Checks every rule that holds at any moment, and notes which editor is open now.
  void check() {
    expect(rig.tester.takeException(), isNull, reason: story);
    for (; _seen < rig.server.sent.length; _seen++) {
      final sent = rig.server.sent[_seen];
      final slot = owner[sent.text];
      expect(slot, isNotNull, reason: '$sent was never typed: $story');
      if (slot!.removed) slot.id = sent.id;
      slot.id ??= sent.id;
      expect(sent.id, slot.id, reason: '$sent, typed in ${slot.name}: $story');
      expect(
        accepted,
        isNot(contains(sent.text)),
        reason: '$sent was already saved: $story',
      );
    }
    accepted.addAll(rig.server.saved.nonNulls);
    expect(accepted, hasLength(rig.server.saved.length), reason: story);
    expect(gate.crowded, isFalse, reason: 'two at once: $story');
    if (chatting) {
      expect(rig.chatHasKeyboard, isTrue, reason: 'keyboard: $story');
      expect(rig.openText, anyOf(isNull, isIn(owner.keys)), reason: story);
    }
    _observe();
  }

  void _observe() {
    final text = paneOpen ? rig.openText : null;
    if (text == null) {
      final lost = (typed ?? '').isNotEmpty && !(current?.removed ?? false);
      expect(lost, isFalse, reason: '"$typed" vanished: $story');
      current = null;
      typed = null;
      return;
    }
    if (typed == text) return;
    expect(typed, isNull, reason: 'the open text changed to "$text": $story');
    if (text.isEmpty) {
      final slot = _Slot('N${slots.length}');
      slots.add(slot);
      current = slot;
      return;
    }
    final slot = owner[text];
    expect(slot, isNotNull, reason: '"$text" is open: $story');
    current = slot;
    if (!slot!.discarded) {
      expect(text, slot.latest, reason: 'old text is open: $story');
    }
  }

  /// The server recovers and the person commits whatever is or comes back open: everything typed is saved.
  Future<void> finish() async {
    steps.add('finish');
    rig.server.reply = null;
    if (!paneOpen) await _reopen();
    for (var i = 0; i < 40; i++) {
      check();
      if (!gate.isEmpty) {
        gate.answer(201);
      } else if (rig.openText != null) {
        _finished();
        await rig.tester.showKeyboard(typing);
        await rig.commit();
        chatting = false;
      } else if (chatting) {
        FocusManager.instance.primaryFocus?.unfocus();
        chatting = false;
      } else {
        break;
      }
      await rig.settle();
    }
    check();
    expect(rig.openText, isNull, reason: 'still open: $story');
    for (final slot in slots) {
      final latest = slot.latest;
      if (slot.discarded || slot.removed || latest == null) continue;
      expect(
        rig.server.texts.where((t) => t == latest),
        hasLength(1),
        reason: '"$latest" in ${slot.name}: $story',
      );
      expect(rig.server.textOf(slot.id!), latest, reason: story);
    }
    expect(
      rig.server.fixture.objects.length,
      lessThanOrEqualTo(slots.length),
      reason: 'placed twice: $story',
    );
  }
}

void main() {
  final seeds = fuzzSeeds(full: 400, quick: 200);
  const perTest = 25;
  for (var from = 0; from < seeds; from += perTest) {
    typingTest('typing survives seeds $from to ${from + perTest - 1}', (
      first,
      _,
    ) async {
      await first.close();
      for (var seed = from; seed < from + perTest; seed++) {
        final rig = await openTyping(first.tester);
        final gate = Gate();
        rig.server.reply = gate.call;
        final model = _Model(rig, gate, seed);
        model.steps.add('seed $seed');
        for (var i = 0; i < 14; i++) {
          await model.step();
          model.check();
        }
        await model.finish();
        await rig.close();
      }
      await first.open();
    });
  }
}
