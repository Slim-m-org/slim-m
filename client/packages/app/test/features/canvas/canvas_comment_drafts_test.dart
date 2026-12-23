// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Text typed into a comment thread on a slow or refusing server: kept, sent once and in order.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/async_wait.dart';
import 'canvas_comment_rig.dart';

void main() {
  threadTest('text typed while a comment posts stays in the box', (rig) async {
    await rig.send('one');
    await rig.tester.enterText(rig.field(), 'two');
    await rig.reply(201);

    expect(rig.bodies, ['one']);
    expect(rig.text(), 'two');
  });

  threadTest('a comment sent while one posts goes out after it', (rig) async {
    await rig.send('one');
    await rig.send('two');
    expect(rig.bodies, ['one']);

    await rig.reply(201);
    await rig.reply(201);

    expect(rig.bodies, ['one', 'two']);
    expect(rig.text(), isEmpty);
    expect([for (final c in rig.comments.skip(3)) c['body']], ['one', 'two']);
  });

  threadTest('text typed on while an edit saves keeps its field open', (
    rig,
  ) async {
    await rig.edit('k2');
    await rig.send('one', 'k2');
    await rig.tester.enterText(rig.field('k2'), 'one two');
    await rig.reply(201);
    expect(rig.text('k2'), 'one two');

    await rig.send('one two', 'k2');
    await rig.reply(201);
    expect(rig.bodies, ['one', 'one two']);
    expect(rig.field('k2'), findsNothing);
  });

  threadTest('a refused comment waits for the box and keeps its id', (
    rig,
  ) async {
    await rig.send('refused');
    await rig.tester.enterText(rig.field(), 'typing');
    await rig.reply(409);
    expect(rig.text(), 'typing');
    expect(find.text('That did not go through. Try again.'), findsOneWidget);

    await rig.send('typing');
    expect(rig.text(), 'refused');
    await rig.reply(201);
    await rig.send('refused');
    await rig.reply(201);

    expect(rig.bodies, ['refused', 'typing', 'refused']);
    expect(rig.sent.last['id'], rig.sent.first['id']);
  });

  threadTest('an edit survives an earlier comment leaving the thread', (
    rig,
  ) async {
    await rig.edit('k2');
    await rig.tester.enterText(rig.field('k2'), 'long edit');
    await rig.delete('k1');

    expect(rig.row('k1'), findsNothing);
    expect(rig.text('k2'), 'long edit');
  });

  threadTest('a comment deleted while it is edited says so', (rig) async {
    await rig.edit('k2');
    await rig.tester.enterText(rig.field('k2'), 'long edit');
    await rig.delete('k2');

    expect(
      find.text('That comment was deleted while you were editing it.'),
      findsOneWidget,
    );
  });

  threadTest('typed text is still there when the thread opens again', (
    rig,
  ) async {
    await rig.edit('k2');
    await rig.tester.enterText(rig.field('k2'), 'half an edit');
    await rig.tester.enterText(rig.field(), 'half a comment');
    await rig.close();
    await rig.open();

    expect(rig.text('k2'), 'half an edit');
    expect(rig.text(), 'half a comment');
    expect(rig.bodies, isEmpty);
  });

  threadTest('a comment refused after the thread closed comes back', (
    rig,
  ) async {
    await rig.send('one');
    await rig.close();
    await rig.reply(409);
    await rig.open();

    expect(rig.text(), 'one');
  });

  threadTest('signing out sends nothing that was still waiting', (rig) async {
    await rig.send('one');
    await rig.send('two');
    rig.container.read(sessionProvider).set(null);
    await rig.reply(201);

    expect(rig.bodies, ['one']);
  });

  threadTest('a comment posted without a reply is not put back in the box', (
    rig,
  ) async {
    await rig.send('one');
    await rig.close();
    await rig.reply(CommentRig.unheard);
    await rig.open();

    expect(rig.text(), isEmpty);
    await rig.send('two');
    await rig.reply(201);
    expect([for (final c in rig.comments.skip(3)) c['body']], ['one', 'two']);
  });

  threadTest('a comment is not put back before the thread is read', (
    rig,
  ) async {
    await rig.send('one');
    await rig.close();
    final reading = rig.reading = Completer();
    await rig.open();
    await rig.reply(CommentRig.unheard);
    // Typed on here, it would be posted a second time.
    expect(rig.text(), isEmpty);

    reading.complete();
    await pumpFrames(rig.tester);
    expect(rig.text(), isEmpty);
    expect(find.text('That did not go through. Try again.'), findsNothing);
  });

  threadTest('the box gives up a comment that turns out to be posted', (
    rig,
  ) async {
    await rig.send('one');
    await rig.reply(CommentRig.unheard);
    expect(rig.text(), 'one');

    await rig.reread();
    expect(rig.text(), isEmpty);
    expect(find.text('That did not go through. Try again.'), findsNothing);
  });

  threadTest('typing on in a comment that turns out to be posted is kept', (
    rig,
  ) async {
    await rig.send('one');
    await rig.reply(CommentRig.unheard);
    await rig.tester.enterText(rig.field(), 'one two');

    await rig.reread();
    expect(rig.text(), 'one two');
  });

  threadTest('a comment posted, then deleted, can be sent again', (rig) async {
    await rig.send('one');
    await rig.reply(CommentRig.unheard);
    final id = rig.sent.single['id'] as String;
    await rig.delete(id);
    expect(rig.text(), 'one');

    await rig.send('one');
    await rig.reply(201);
    expect(rig.text(), 'one');
    await rig.send('one');
    await rig.reply(201);
    expect(rig.text(), isEmpty);
    expect(rig.comments.last['body'], 'one');
    expect(rig.comments.last['id'], isNot(id));
  });
}
