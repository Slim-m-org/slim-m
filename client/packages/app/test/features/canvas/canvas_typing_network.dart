// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the typing model keeps track of: the requests on the wire, and each object text was typed into.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_typed_text.dart';
import 'package:slimm_app/src/features/canvas/providers/text_outbox.dart';

import 'canvas_typing_support.dart';

/// Holds each request with text until told what becomes of it, on its way in and again on its way back.
class TypingNetwork {
  final held = <({SentText request, bool stored, Completer<int> verdict})>[];

  /// Answers everything at once from now on.
  bool open = false;

  /// Refuses everything as a server that is down does.
  bool down = false;

  FutureOr<int> receive(SentText request) => _hold(request, stored: false);

  FutureOr<bool> reply(SentText request) async =>
      await _hold(request, stored: true) == 201;

  FutureOr<int> _hold(SentText request, {required bool stored}) {
    if (down) return stored ? TypingServer.unheard : 503;
    if (open) return 201;
    final verdict = Completer<int>();
    held.add((request: request, stored: stored, verdict: verdict));
    return verdict.future;
  }

  void answer(int status, int at) {
    held.removeAt(at).verdict.complete(status);
  }

  bool get isEmpty => held.isEmpty;

  /// Whether two requests about one object are held at once.
  bool get crowded => {for (final h in held) h.request.id}.length < held.length;
}

/// The steps of one seed. Each is left out, taken as often as usual or far more often, since what goes wrong only when two rare steps meet never does while all are rare.
class TypingMix {
  TypingMix(
    Random random,
    Map<Future<void> Function(), int> usual, {
    required Set<Future<void> Function()> always,
  }) {
    for (final MapEntry(key: step, value: weight) in usual.entries) {
      final often = const [0, 1, 1, 4][random.nextInt(4)];
      _weights[step] = weight * max(often, always.contains(step) ? 1 : 0);
    }
  }

  final _weights = <Future<void> Function(), int>{};

  Future<void> Function() pick(Random random) {
    var at = random.nextInt(_weights.values.reduce((a, b) => a + b));
    for (final MapEntry(key: step, value: weight) in _weights.entries) {
      if ((at -= weight) < 0) return step;
    }
    throw StateError('no step');
  }
}

/// Where on the board the person types: the three objects there, and empty places.
const typingSpots = [
  noteX,
  noteY,
  boxT,
  Offset(700, 500),
  Offset(1000, 500),
  Offset(1000, 300),
];

/// The one word that tells a text from every other.
String wordOf(String text) => text.split(' ').last;

/// One object someone types into, as the person at the keyboard thinks of it.
class TypingSlot {
  TypingSlot(this.name, {this.id, this.latest});

  final String name;

  /// The server's id once a request named it.
  String? id;

  /// The ids it had before a request placed it anew.
  final earlier = <String>{};

  /// The newest text the person finished typing or ticking here.
  String? latest;

  /// Escape, an emptied field, an undo or a redo: [latest] may give way to an earlier text of this object.
  bool loose = false;

  /// Taken off the board by the person, so its text goes with it.
  bool dropped = false;

  /// Taken off the board by someone else.
  bool removed = false;

  /// Removed with [latest] not saved yet, so that text comes back or the person is told.
  bool owed = false;

  /// What an editor opening here shows; a tick that was refused is taken back.
  Matcher get newest => latest!.startsWith('- [')
      ? endsWith('] ${wordOf(latest!)}')
      : equals(latest);
}

/// The objects someone types into: the three on the board, and each one made since.
class TypingSlots extends Iterable<TypingSlot> {
  TypingSlots(this.rig) {
    for (final slot in _all) {
      owner[slot.latest!] = slot;
    }
  }

  final TypingRig rig;
  final _all = <TypingSlot>[
    TypingSlot('X', id: 'X', latest: 'xx'),
    TypingSlot('Y', id: 'Y', latest: 'yy'),
    TypingSlot('T', id: 'T', latest: 'tt'),
  ];

  /// Whose text each word is; every one is typed once.
  final owner = <String, TypingSlot>{};

  @override
  Iterator<TypingSlot> get iterator => _all.iterator;

  /// One of [from] by chance, or of all when it is empty.
  TypingSlot pick(Random random, {List<TypingSlot> from = const []}) {
    final some = from.isEmpty ? _all : from;
    return some[random.nextInt(some.length)];
  }

  TypingSlot add() {
    final slot = TypingSlot('N${_all.length}');
    _all.add(slot);
    return slot;
  }

  TypingSlot? ownerOf(String? text) =>
      text == null ? null : owner[wordOf(text)];

  TextOutbox<CanvasTyped> get outbox =>
      rig.container.read(canvasTextOutboxProvider);

  List<TypingSlot> get waiting => [
    for (final slot in _all)
      if (outbox.onItsWay(slot.id ?? '') != null) slot,
  ];

  /// Whether the server holds the words of [slot]; a tick alone is no loss.
  bool isSaved(TypingSlot slot) =>
      wordOf(rig.server.textOf(slot.id!)!) == wordOf(slot.latest!);

  Map<TypingSlot, String?> get _onServer => {
    for (final slot in _all) slot: rig.server.textOf(slot.id ?? ''),
  };

  Map<TypingSlot, String?> _before = const {};

  /// Whether an undo or a redo started since the last [checkChanged], or runs still.
  bool get changed => _before.isNotEmpty;

  /// An undo or a redo starts.
  void changing() => _before = _onServer;

  /// What it changed is no longer the newest text typed.
  void checkChanged({required bool running}) {
    if (_before.isEmpty) return;
    final now = _onServer;
    for (final MapEntry(key: slot, value: text) in _before.entries) {
      if (now[slot] == text) continue;
      if (now[slot] != null) slot.dropped = false;
      if (now[slot] != slot.latest) slot.loose = true;
    }
    _before = running ? now : const {};
  }
}
