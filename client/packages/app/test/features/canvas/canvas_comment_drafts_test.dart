// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Text typed into a comment thread on a slow or refusing server: kept, sent once and in order.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/widgets/canvas_comments_panel.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import 'canvas_pane_harness.dart';

Map<String, dynamic> _comment(String id, String body) => {
  'id': id,
  'channel_id': 'c1',
  'object_id': 'o1',
  'author_id': 'me',
  'body': body,
  'created_at': 1,
  'edited_at': null,
  'mentions': <String>[],
};

class _Rig {
  _Rig(this.tester) {
    fixture.routes = _answer;
    container = fixture.container(
      extraOverrides: [myChannelPermissionsProvider('c1').overrideWithValue(0)],
    );
  }

  final WidgetTester tester;
  final fixture = CanvasPaneFixture();
  late final ProviderContainer container;
  final sent = <Map<String, dynamic>>[];
  final _held = <Completer<int>>[];

  /// Whether writes wait for [reply] rather than land at once.
  bool hold = true;
  var comments = [
    _comment('k1', 'first'),
    _comment('k2', 'second'),
    _comment('k3', 'third'),
  ];

  List<String> get bodies => [for (final s in sent) s['body'] as String];

  Future<http.Response?> _answer(http.Request request) async {
    final path = request.url.path;
    if (!path.contains('/comments')) return null;
    if (request.method == 'GET') {
      return jsonResponse({
        'comments': comments,
        'resolved': false,
        'version': 1,
      });
    }
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    sent.add(body);
    var status = 201;
    if (hold) {
      final held = Completer<int>();
      _held.add(held);
      status = await held.future;
    }
    if (status != 201) {
      return http.Response(
        jsonEncode({'error': 'no'}),
        status,
        headers: {'content-type': 'application/json'},
      );
    }
    final id = body['id'] as String? ?? request.url.pathSegments.last;
    final made = _comment(id, body['body'] as String);
    comments = comments.any((c) => c['id'] == id)
        ? [for (final c in comments) c['id'] == id ? made : c]
        : [...comments, made];
    return jsonResponse(made);
  }

  Future<void> open() => _pump(
    const SingleChildScrollView(
      child: CanvasCommentsPanel(
        channelId: 'c1',
        objectId: 'o1',
        canWrite: true,
        canModerate: false,
      ),
    ),
  );

  Future<void> close() => _pump(const SizedBox());

  Future<void> _pump(Widget body) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(body: body),
        ),
      ),
    );
    await pumpFrames(tester);
  }

  Finder row(String id) => find.byKey(ValueKey('canvas-comment-$id'));

  Finder field([String? id]) {
    final all = find.byKey(const ValueKey('canvas-comment-field'));
    return id == null ? all.last : find.descendant(of: row(id), matching: all);
  }

  String text([String? id]) =>
      tester.widget<AppInput>(field(id)).controller!.text;

  Future<void> send(String text, [String? id]) async {
    await tester.enterText(field(id), text);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester);
  }

  Future<void> edit(String id) async {
    await tester.tap(
      find.descendant(of: row(id), matching: find.byTooltip('Edit comment')),
    );
    await pumpFrames(tester);
  }

  Future<void> reply(int status) async {
    _held.removeAt(0).complete(status);
    await pumpFrames(tester);
  }

  /// Someone, or another device of this person, deletes [id].
  Future<void> delete(String id) async {
    comments = [
      for (final c in comments)
        if (c['id'] != id) c,
    ];
    fixture.events.add(
      api.CanvasCommentChanged(
        channelId: 'c1',
        objectId: 'o1',
        action: api.CanvasCommentAction.deleted,
        commentId: id,
        version: 5,
      ),
    );
    await pumpFrames(tester);
  }
}

void main() {
  void threadTest(String name, Future<void> Function(_Rig rig) body) =>
      testWidgets(name, (tester) async {
        tester.view.physicalSize = const Size(900, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = _Rig(tester);
        addTearDown(rig.container.dispose);
        addTearDown(rig.fixture.events.close);
        await rig.open();
        await body(rig);
        rig.hold = false;
        await rig.close();
        while (rig._held.isNotEmpty) {
          await rig.reply(201);
        }
        expect(tester.takeException(), isNull);
      });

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
}
