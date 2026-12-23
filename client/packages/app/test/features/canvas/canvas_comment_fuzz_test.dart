// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One person writing comments at random over a server that refuses some and loses the answer to others: each is posted once, or waits in the box.
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import '../../support/fuzz_budget.dart';
import 'canvas_comment_rig.dart';
import 'canvas_typing_support.dart' show letPlatformAnswer, seedEnv;

class _Model {
  _Model(this.rig, this.seed) : random = Random(seed) {
    rig.announces = random.nextBool();
  }

  final CommentRig rig;
  final int seed;
  final Random random;
  late final steps = <String>['seed $seed'];

  /// What was sent, or left in the box of a closed thread, and not thrown away since.
  final owed = <String>{};

  /// The last text saved on each comment, while it is there.
  final edits = <String, String>{};
  bool open = true;
  int _words = 0;

  String get story => steps.join(', ');
  List<String> get posted => [
    for (final c in rig.comments) c['body'] as String,
  ];

  String _next() => 'word${++_words}';

  Future<void> step() async {
    final roll = random.nextInt(100);
    if (!open) return roll < 50 ? _toggle() : _reply();
    if (roll < 25) return _type();
    if (roll < 45) return _send();
    if (roll < 55) return _edit();
    if (roll < 62) return _toggle();
    if (roll < 68) return _delete();
    if (roll < 72) return _reread();
    return _reply();
  }

  Future<void> _type() async {
    final word = _next();
    steps.add('type $word');
    // What a refusal put in the box is thrown away with it.
    owed.remove(rig.text());
    await rig.tester.enterText(rig.field(), word);
    await rig.tester.pump();
  }

  Future<void> _send() async {
    final text = rig.text();
    if (text.isEmpty) return;
    steps.add('send $text');
    owed.add(text);
    await rig.send(text);
  }

  Future<void> _edit() async {
    final comment = rig.comments[random.nextInt(rig.comments.length)];
    final id = comment['id'] as String;
    if (!await rig.reveal(id)) return;
    owed.remove(comment['body']);
    final word = _next();
    steps.add('edit $id to $word');
    if (!rig.editing(id)) await rig.edit(id);
    await rig.send(edits[id] = word, id);
  }

  Future<void> _toggle() async {
    steps.add(open ? 'close' : 'open');
    if (open && rig.text().isNotEmpty) owed.add(rig.text());
    open = !open;
    await (open ? rig.open() : rig.close());
  }

  Future<void> _delete() async {
    final gone = rig.comments[random.nextInt(rig.comments.length)];
    if (rig.comments.length < 2) return;
    steps.add('delete ${gone['body']}');
    owed.remove(gone['body']);
    edits.remove(gone['id']);
    await rig.delete(gone['id'] as String);
  }

  Future<void> _reread() async {
    steps.add('read again');
    await rig.reread();
  }

  Future<void> _reply() async {
    if (!rig.waiting) return open ? _type() : _toggle();
    final roll = random.nextInt(10);
    final status = roll < 5
        ? 201
        : roll < 8
        ? CommentRig.unheard
        : 503;
    steps.add('reply $status');
    await rig.reply(status);
  }

  void check() {
    expect(rig.tester.takeException(), isNull, reason: story);
    expect(posted.toSet(), hasLength(posted.length), reason: 'twice: $story');
    if (!open || rig.waiting) return;
    final box = rig.text();
    final heard = rig.shown;
    expect(
      heard.contains(box) && box.isNotEmpty,
      isFalse,
      reason: '"$box" is posted and in the box: $story',
    );
  }

  Future<String?> _openEdit() async {
    for (final id in edits.keys) {
      if (await rig.reveal(id) && rig.editing(id)) return id;
    }
    return null;
  }

  Future<void> finish() async {
    steps.add('finish');
    rig.hold = false;
    while (rig.waiting) {
      await rig.reply(201);
    }
    if (!open) await _toggle();
    await rig.reread();
    for (var i = 0; i < 40; i++) {
      check();
      final edit = await _openEdit();
      if (edit != null) {
        await rig.send(edits[edit]!, edit);
      } else if (rig.text().isNotEmpty) {
        owed.add(rig.text());
        await rig.send(rig.text());
      } else {
        break;
      }
    }
    expect(rig.text(), isEmpty, reason: 'still in the box: $story');
    final kept = {for (final c in rig.comments) c['id']: c['body']};
    for (final MapEntry(key: id, value: word) in edits.entries) {
      owed.remove(kept[id]);
      expect(kept[id], word, reason: 'the edit of $id: $story');
    }
    expect(posted, containsAll(owed), reason: story);
  }
}

void main() {
  final first = seedEnv('COMMENT_FUZZ_FIRST', 0);
  final seeds = seedEnv('COMMENT_FUZZ_SEEDS', fuzzSeeds(full: 600, quick: 5));
  for (var from = first; from < first + seeds; from += 40) {
    final end = min(from + 40, first + seeds);
    threadTest('comments survive seeds $from to ${end - 1}', (thread) async {
      await thread.close();
      for (var seed = from; seed < end; seed++) {
        final rig = CommentRig(thread.tester);
        await rig.open();
        final model = _Model(rig, seed);
        for (var i = 0; i < 40; i++) {
          await model.step();
          model.check();
        }
        await model.finish();
        await rig.end();
        await letPlatformAnswer(rig.tester);
      }
      await thread.open();
    });
  }
}
