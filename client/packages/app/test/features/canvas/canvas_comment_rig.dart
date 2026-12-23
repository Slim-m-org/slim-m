// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One open comment thread over a server that answers comments the way the real one does.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/providers/canvas_comments.dart';
import 'package:slimm_app/src/features/canvas/widgets/canvas_comments_panel.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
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

const _key = (channelId: 'c1', objectId: 'o1');

class CommentRig {
  CommentRig(this.tester) {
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
  final _deleted = <String>{};
  int _version = 1;

  /// What [reply] is told for a write that lands although its answer never arrives.
  static const unheard = 0;

  /// Whether the thread hears of a new comment by itself, besides the reply.
  bool announces = false;

  /// Holds the thread's read back while set.
  Completer<void>? reading;

  bool get waiting => _held.isNotEmpty;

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
      await reading?.future;
      return jsonResponse({
        'comments': comments,
        'resolved': false,
        'version': _version,
      });
    }
    final sentBody = jsonDecode(request.body) as Map<String, dynamic>;
    sent.add(sentBody);
    var status = 201;
    if (hold) {
      final held = Completer<int>();
      _held.add(held);
      status = await held.future;
    }
    if (status != 201 && status != unheard) return _refusal(status);
    final id = sentBody['id'] as String?;
    final made = id == null
        ? _edited(request.url.pathSegments.last, sentBody['body'] as String)
        : _posted(id, sentBody['body'] as String);
    if (status == unheard) throw http.ClientException('no answer');
    return made;
  }

  /// A repeated post is answered like the first; an id deleted since is spent.
  http.Response _posted(String id, String body) {
    final held = comments.where((c) => c['id'] == id).firstOrNull;
    if (held != null && held['body'] == body) return jsonResponse(held);
    if (held != null || _deleted.contains(id)) {
      return _refusal(409, 'that comment id is already in use');
    }
    final made = _comment(id, body);
    comments = [...comments, made];
    _announce(api.CanvasCommentAction.created, id);
    return jsonResponse(made);
  }

  http.Response _edited(String id, String body) {
    if (comments.every((c) => c['id'] != id)) return _refusal(404);
    final made = _comment(id, body);
    comments = [for (final c in comments) c['id'] == id ? made : c];
    return jsonResponse(made);
  }

  http.Response _refusal(int status, [String why = 'no']) => http.Response(
    jsonEncode({'error': why}),
    status,
    headers: {'content-type': 'application/json'},
  );

  /// Tells the open thread of a change, as the live socket does.
  void _announce(api.CanvasCommentAction action, String id) {
    if (!announces && action != api.CanvasCommentAction.deleted) return;
    final held = comments.where((c) => c['id'] == id).firstOrNull;
    fixture.events.add(
      api.CanvasCommentChanged(
        channelId: 'c1',
        objectId: 'o1',
        action: action,
        commentId: id,
        comment: held == null ? null : api.CanvasComment.fromJson(held),
        version: ++_version,
      ),
    );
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

  /// Closes the thread for good, once everything still waiting has landed.
  Future<void> end() async {
    hold = false;
    await close();
    while (waiting) {
      await reply(201);
    }
    container.dispose();
    await fixture.events.close();
  }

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

  bool editing(String id) => field(id).evaluate().isNotEmpty;

  /// The comments the open thread shows.
  Set<String> get shown => {
    for (final c in container.read(canvasThreadProvider(_key)).comments) c.body,
  };

  Future<void> send(String text, [String? id]) async {
    await tester.enterText(field(id), text);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester);
  }

  /// Scrolls the thread to [id], whose row and open edit are not built while out of view; false when it is not shown.
  Future<bool> reveal(String id) async {
    bool built(String id) => row(id).evaluate().isNotEmpty;
    final any = comments.map((c) => c['id'] as String).where(built).firstOrNull;
    if (any == null || built(id)) return any != null;
    final list = Scrollable.of(tester.element(row(any))).position..jumpTo(0);
    await tester.pump();
    while (!built(id) && list.extentAfter > 0) {
      list.jumpTo(list.pixels + min(100, list.extentAfter));
      await tester.pump();
    }
    return built(id);
  }

  Future<void> edit(String id) async {
    final button = find.descendant(
      of: row(id),
      matching: find.byTooltip('Edit comment'),
    );
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await pumpFrames(tester);
  }

  Future<void> reply(int status) async {
    _held.removeAt(0).complete(status);
    await pumpFrames(tester);
  }

  /// The thread is read again, as after a reconnect.
  Future<void> reread() async {
    unawaited(container.read(canvasThreadProvider(_key).notifier).load());
    await pumpFrames(tester);
  }

  /// Someone, or another device of this person, deletes [id].
  Future<void> delete(String id) async {
    comments = [
      for (final c in comments)
        if (c['id'] != id) c,
    ];
    _deleted.add(id);
    _announce(api.CanvasCommentAction.deleted, id);
    await pumpFrames(tester);
  }
}

/// Runs [body] over an open thread, then lets everything still waiting land.
void threadTest(String name, Future<void> Function(CommentRig rig) body) =>
    testWidgets(name, (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final rig = CommentRig(tester);
      await rig.open();
      await body(rig);
      await rig.end();
      expect(tester.takeException(), isNull);
    });
