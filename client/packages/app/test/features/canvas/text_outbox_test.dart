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
