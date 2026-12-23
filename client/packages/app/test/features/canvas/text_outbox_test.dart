// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Text on its way: one request per key at a time, the newest text last, refused text kept until it is shown again.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show SessionStore;
import 'package:slimm_app/src/features/canvas/providers/canvas_typed_text.dart';
import 'package:slimm_app/src/features/canvas/providers/text_outbox.dart';
import 'package:slimm_app/src/providers/providers.dart';

class _Wire {
  final sent = <(String, String?)>[];
  final _replies = <Completer<bool>>[];

  Future<bool> send(String text, String? accepted) {
    sent.add((text, accepted));
    final reply = Completer<bool>();
    _replies.add(reply);
    return reply.future;
  }

  Future<void> answer(bool accepted) async {
    if (_replies.isEmpty) return;
    _replies.removeAt(0).complete(accepted);
    await pumpEventQueue();
  }
}

void main() {
  late _Wire wire;
  late TextOutbox<String> outbox;
  setUp(() {
    wire = _Wire();
    outbox = TextOutbox<String>();
  });

  List<String> refused() => [for (final r in outbox.refused) r.text];

  test('sends one request per key, then only the newest text', () async {
    for (final text in ['one', 'two', 'three']) {
      outbox.submit('a', text, wire.send);
      await pumpEventQueue();
    }
    outbox.submit('b', 'other', wire.send);
    await pumpEventQueue();
    expect(wire.sent, [('one', null), ('other', null)]);
    expect(outbox.onItsWay('a'), 'three');

    await wire.answer(true);
    expect(wire.sent.last, ('three', 'one'));
    await wire.answer(true);
    await wire.answer(true);
    expect(outbox.onItsWay('a'), isNull);
    expect(refused(), isEmpty);
  });

  test('the first text replaces what the server held', () async {
    outbox
      ..submit('a', 'one', wire.send, held: 'zero')
      // Shown on the board by now, so it is not what the server holds.
      ..submit('a', 'two', wire.send, held: 'one');
    await pumpEventQueue();
    expect(wire.sent, [('two', 'zero')]);

    outbox.submit('a', 'three', wire.send);
    expect([for (final q in outbox.queued) q.text], ['three']);
    await wire.answer(false);
    expect(wire.sent.last, ('three', 'zero'));

    outbox
      ..submit('a', 'four', wire.send)
      ..rebase('a', 'from afar');
    await wire.answer(false);
    expect(wire.sent.last, ('four', 'from afar'));
  });

  test('forgetting hands back the newest text', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    expect(outbox.forget('a'), 'one');
    outbox.submit('a', 'two', wire.send);
    expect(outbox.forget('a'), 'two');
    expect(outbox.forget('b'), isNull);
    await wire.answer(false);
    outbox.keep('a', 'refused');
    expect(outbox.forget('a'), 'refused');
  });

  test('going back to the text being sent drops the newer one', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    outbox
      ..submit('a', 'two', wire.send)
      ..submit('a', 'one', wire.send);
    await wire.answer(true);

    expect(wire.sent, [('one', null)]);
  });

  test('refused text is kept until an editor takes it', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    await wire.answer(false);

    expect(refused(), ['one']);
    expect(outbox.takeRefused('a'), 'one');
    expect(refused(), isEmpty);
  });

  test('newer text goes out after a refusal and nothing comes back', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    outbox.submit('a', 'two', wire.send);
    await wire.answer(false);
    expect(wire.sent.last, ('two', null));
    expect(refused(), isEmpty);
    await wire.answer(true);
    expect(refused(), isEmpty);
  });

  test('forgotten text is neither sent nor brought back', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    outbox
      ..submit('a', 'two', wire.send)
      ..forget('a');
    await wire.answer(false);

    expect(wire.sent, [('one', null)]);
    expect(refused(), isEmpty);
  });

  test('text kept while an older one is refused stays the kept one', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    outbox.keep('a', 'newer');
    await wire.answer(false);

    expect(refused(), ['newer']);
  });

  test('text kept takes the place of what still waits', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    outbox
      ..submit('a', 'two', wire.send)
      ..keep('a', 'newer');
    await wire.answer(true);

    expect(wire.sent, [('one', null)]);
    expect(refused(), ['newer']);
  });

  test('text kept is the last of what waits', () {
    outbox
      ..keep('a', 'one')
      ..keep('b', 'two')
      ..keep('a', 'one more');
    expect(refused(), ['two', 'one more']);
  });

  test('text whose thing is gone stops trying and stays away', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    expect(outbox.comesBack('a'), isTrue);
    outbox.forget('a');
    expect((outbox.comesBack('a'), outbox.stopped('a')), (false, false));

    outbox.forget('a', gone: true);
    expect(outbox.stopped('a'), isTrue);
    await wire.answer(false);
    expect(refused(), isEmpty);
    expect(outbox.stopped('a'), isFalse);
  });

  test('a refused change nobody typed brings the typed text back', () async {
    outbox.submit('a', 'one', wire.send, held: 'zero');
    await pumpEventQueue();
    outbox
      ..submit('a', 'two', wire.send)
      ..submit('a', 'ticked', wire.send, typed: false);
    await wire.answer(true);
    expect(wire.sent, [('one', 'zero'), ('ticked', 'one')]);
    await wire.answer(false);
    expect(refused(), ['two']);

    outbox.submit('b', 'ticked', wire.send, typed: false);
    await pumpEventQueue();
    await wire.answer(false);
    expect(refused(), ['two']);
  });

  test('who waits for text hears about the newest of it', () async {
    expect(outbox.settled((_) => true), isNull);
    outbox
      ..submit('a', 'one', wire.send)
      ..submit('b', 'other', wire.send);
    await pumpEventQueue();
    outbox.submit('a', 'two', wire.send);
    bool? taken;
    unawaited(
      outbox.settled((t) => t != 'other')!.then((t) => taken = t.taken),
    );

    await wire.answer(false);
    expect(taken, isNull);
    await wire.answer(true);
    expect(taken, isNull);
    await wire.answer(true);
    expect(taken, isTrue);
  });

  test('a ticked box leaves text that waits to be shown again', () async {
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    await wire.answer(false);
    outbox.submit('a', 'ticked', wire.send, typed: false);
    await pumpEventQueue();
    await wire.answer(true);
    expect(outbox.takeRefused('a'), 'one');
  });

  test('who waits follows text that goes on under another key', () async {
    outbox.submit('a', 'one', (text, _) async {
      await wire.send(text, null);
      outbox.submit('b', 'one', wire.send, movedFrom: 'a');
      return true;
    });
    await pumpEventQueue();
    bool? taken;
    var texts = ['one'];
    unawaited(
      outbox.settled((_) => true)!.then((t) {
        taken = t.taken;
        texts = [...t.saved, ...t.refused];
      }),
    );
    await wire.answer(true);
    expect((taken, wire.sent.length), (null, 2));
    // Who asks now hears of the newest text alone.
    outbox.submit('b', 'two', wire.send);
    final asked = outbox.settled((_) => true)!;
    await wire.answer(true);
    await wire.answer(true);
    expect(taken, isFalse);
    expect(texts, isEmpty);
    expect((await asked).saved, ['two']);
  });

  for (final (name, change) in <(String, void Function())>[
    ('newer text', () => outbox.submit('a', 'two', wire.send)),
    ('text thrown away', () => outbox.forget('a')),
    ('a refusal', () => wire.answer(false)),
  ]) {
    test('$name fails the wait for text', () async {
      outbox.submit('a', 'one', wire.send);
      await pumpEventQueue();
      final settled = outbox.settled((_) => true)!;
      change();
      await wire.answer(true);
      await wire.answer(true);
      expect((await settled).taken, isFalse);
    });
  }

  test('a send that throws counts as refused', () async {
    outbox.submit('a', 'one', (_, _) async => throw StateError('no'));
    await pumpEventQueue();

    expect(refused(), ['one']);
  });

  test('nothing is sent or kept once the account is gone', () async {
    var signedIn = true;
    outbox = TextOutbox<String>(isCurrent: () => signedIn);
    outbox.submit('a', 'one', wire.send);
    await pumpEventQueue();
    outbox.submit('a', 'two', wire.send);
    signedIn = false;
    await wire.answer(false);
    outbox.submit('b', 'three', wire.send);
    await pumpEventQueue();

    expect(wire.sent, [('one', null)]);
    expect(refused(), isEmpty);
  });

  test('text not started when the outbox ends is never sent', () async {
    outbox
      ..submit('a', 'one', wire.send)
      ..end();
    await pumpEventQueue();

    expect(wire.sent, isEmpty);
  });

  test('an account leaving takes its waiting text along', () {
    final container = ProviderContainer(
      overrides: [sessionProvider.overrideWithValue(SessionStore())],
    );
    final notes = container.read(canvasTextOutboxProvider);
    final comments = container.read(canvasCommentOutboxProvider);
    comments.keep('k', (threadId: 't', id: 'k', body: 'text', isNew: true));
    container.dispose();

    expect((notes.ended, comments.ended), (true, true));
    expect(comments.refused, isEmpty);
  });
}
