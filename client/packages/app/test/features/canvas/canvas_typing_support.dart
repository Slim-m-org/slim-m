// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the typed-text tests share: a server whose answers a test holds back or refuses, a pane over two notes and a text box, and the keys and clicks that type into them.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_pane_harness.dart';

const noteX = Offset(200, 150);
const noteY = Offset(600, 150);
const boxT = Offset(200, 420);
const emptyBoard = Offset(700, 500);

/// One placement or edit as the server received it.
class SentText {
  SentText(this.kind, this.id, this.text);

  /// `place` or `edit`.
  final String kind;
  final String id;
  final String? text;

  @override
  String toString() => '$kind ${id.length > 8 ? 'new' : id} "$text"';
}

/// Answers placements and edits like the server does: a repeated id changes nothing, a removed one is refused.
class TypingServer {
  TypingServer(this.fixture) {
    fixture.routes = _answer;
  }

  final CanvasPaneFixture fixture;
  final sent = <SentText>[];

  /// The status for a request, awaited first, so a test can hold a reply back; 201 when unset.
  FutureOr<int> Function(SentText request)? reply;

  final removed = <String>{};

  /// The texts of the requests that were accepted.
  final saved = <String?>[];

  /// The op stream's head: every accepted change takes the next one and is echoed to everyone, its author included.
  late int _seq = fixture.objects.length;

  String? textOf(String id) => switch (_find(id)) {
    {'props': final Map<String, dynamic> props} => props['text'] as String?,
    _ => null,
  };

  List<String> get texts => [
    for (final o in fixture.objects) (o['props'] as Map)['text'] as String,
  ];

  Map<String, dynamic>? _find(String id) =>
      fixture.objects.where((o) => o['id'] == id).firstOrNull;

  Future<http.Response?> _answer(http.Request request) async {
    if (request.method != 'POST') return null;
    final path = request.url.path;
    final body = path.endsWith('/canvas/objects') || path.endsWith('/ops')
        ? jsonDecode(request.body) as Map<String, dynamic>
        : const <String, dynamic>{};
    if (path.endsWith('/canvas/objects')) return _place(body);
    return switch (path.endsWith('/ops') ? body['kind'] : null) {
      'edit' => _edit(body),
      'move' => _move(body),
      _ => null,
    };
  }

  Future<http.Response> _place(Map<String, dynamic> body) async {
    final id = body['id'] as String;
    final props = body['props'] as Map<String, dynamic>;
    final request = SentText('place', id, props['text'] as String?);
    sent.add(request);
    final status = await reply?.call(request) ?? 201;
    if (removed.contains(id)) {
      return _refusal(409, 'that object was removed');
    }
    if (status != 201) return _refusal(status, 'no');
    saved.add(request.text);
    var held = _find(id);
    if (held == null) {
      held = {
        ...canvasObjectJson(id, seq: ++_seq),
        for (final key in ['kind', 'x', 'y', 'w', 'h']) key: body[key],
        'props': {...props},
      };
      fixture.objects = [...fixture.objects, held];
      fixture.events.add(
        api.CanvasObjectPlaced(
          channelId: 'c1',
          object: api.CanvasObject.fromJson(held),
        ),
      );
    }
    return _json(held);
  }

  Future<http.Response> _edit(Map<String, dynamic> body) async {
    final id = body['object_id'] as String;
    final props = body['props'] as Map<String, dynamic>;
    final request = SentText('edit', id, props['text'] as String?);
    sent.add(request);
    final status = await reply?.call(request) ?? 201;
    final held = _find(id);
    if (held == null) return _refusal(404, 'no such object');
    if (status != 201) return _refusal(status, 'no');
    saved.add(request.text);
    held['props'] = {...held['props'] as Map<String, dynamic>, ...props};
    fixture.events.add(
      api.CanvasObjectEdited(
        channelId: 'c1',
        seq: ++_seq,
        opId: body['id'] as String,
        objectId: id,
        props: {...held['props'] as Map<String, dynamic>},
      ),
    );
    return _accepted(body);
  }

  /// A note growing to hold its text.
  http.Response _move(Map<String, dynamic> body) {
    final held = _find(body['object_id'] as String);
    if (held == null) return _refusal(404, 'no such object');
    for (final key in ['x', 'y', 'w', 'h']) {
      held[key] = body[key];
    }
    fixture.events.add(
      api.CanvasObjectMoved(
        channelId: 'c1',
        seq: ++_seq,
        opId: body['id'] as String,
        objectId: held['id'] as String,
        x: held['x'] as double,
        y: held['y'] as double,
        w: held['w'] as double,
        h: held['h'] as double,
      ),
    );
    return _accepted(body);
  }

  http.Response _accepted(Map<String, dynamic> body) => _json({
    'op': {
      'id': body['id'],
      'seq': _seq,
      'kind': body['kind'],
      'affected': 1,
      'created_at': 0,
    },
    'fresh': true,
  });

  /// Someone else deletes [id].
  void remove(String id) {
    removed.add(id);
    fixture.events.add(
      api.CanvasObjectsRemoved(
        channelId: 'c1',
        seq: ++_seq,
        opId: 'removal-$_seq',
        objectIds: [id],
      ),
    );
    fixture.objects = [
      for (final o in fixture.objects)
        if (o['id'] != id) o,
    ];
  }

  http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    201,
    headers: {'content-type': 'application/json'},
  );

  http.Response _refusal(int status, String error) => http.Response(
    jsonEncode({'error': error}),
    status,
    headers: {'content-type': 'application/json'},
  );
}

Map<String, dynamic> _object(
  String id,
  String kind,
  Offset centre,
  Size size,
  Map<String, dynamic> props,
) => {
  ...canvasObjectJson(id),
  'kind': kind,
  'x': centre.dx - size.width / 2,
  'y': centre.dy - size.height / 2,
  'w': size.width,
  'h': size.height,
  'props': props,
};

/// A chat box's stand-in under the board.
final chat = find.byKey(const ValueKey('chat'));

class TypingRig {
  TypingRig(this.tester, this.server, this.container);

  final WidgetTester tester;
  final TypingServer server;
  final ProviderContainer container;
  final chatFocus = FocusNode();

  CanvasDocument get document => surfaceDocument(tester);

  Future<void> open() async {
    await pumpCanvasPane(
      tester,
      container,
      tool: 'Pan',
      below: TextField(key: const ValueKey('chat'), focusNode: chatFocus),
    );
    await pumpFrames(tester);
  }

  Future<void> close() async {
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const SizedBox()),
    );
    await pumpFrames(tester);
  }

  Future<void> click(Offset world) async {
    final gesture = await tester.startGesture(
      screenFor(tester, world),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 120));
  }

  /// A double click, which opens the note or text box at [world], or a new box on empty board.
  Future<void> doubleClick(Offset world) async {
    // Past the window in which this first click would pair with an earlier one.
    await tester.pump(const Duration(milliseconds: 600));
    await click(world);
    await click(world);
    await pumpFrames(tester, frames: 5);
  }

  Future<void> tool(String label) async {
    await tester.tap(find.bySemanticsLabel(label));
    await tester.pump();
  }

  /// Opens a draft note at [world] with the Note tool.
  Future<void> newNote(Offset world) async {
    // Pressing an armed tool puts it down.
    await tool('Pan');
    await tool('Note');
    await click(world);
    await pumpFrames(tester, frames: 5);
  }

  Future<void> type(String text) async {
    await tester.enterText(typing, text);
    await tester.pump();
  }

  Future<void> commit() async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle();
  }

  Future<void> escape() async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
  }

  /// The server says this board is too far behind to follow, so it is emptied and read again.
  Future<void> hardReset() async {
    server.fixture.opsReset = true;
    unawaited(
      container.read(canvasEngineProvider('c1').notifier).sync.catchUp(),
    );
    await pumpFrames(tester, frames: 1);
    server.fixture.opsReset = false;
    await settle();
  }

  Future<void> settle() => pumpFrames(tester, frames: 5);

  /// The open editor's field, or null when none is open.
  EditableText? get field {
    EditableText? found;
    void visit(Element element) {
      final widget = element.widget;
      if (widget is EditableText) found = widget;
      if (found == null) element.visitChildren(visit);
    }

    typing.evaluate().forEach(visit);
    return found;
  }

  String? get openText => field?.controller.text;

  bool get chatHasKeyboard => chatFocus.hasFocus;
}

final noteField = find.byKey(const ValueKey('canvas-note-editor-rect'));

/// The one open editor's field, a note's or a text box's.
final typing = find.byWidgetPredicate(
  (w) =>
      w.key == const ValueKey('canvas-text-editor-rect') ||
      w.key == const ValueKey('canvas-note-editor-rect'),
);

/// A pane over notes X and Y and text box T.
Future<TypingRig> openTyping(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 860);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = CanvasPaneFixture()
    ..objects = [
      _object('X', 'note', noteX, const Size(220, 160), {'text': 'xx'}),
      _object('Y', 'note', noteY, const Size(220, 160), {'text': 'yy'}),
      _object('T', 'text', boxT, const Size(240, 34), {
        'text': 'tt',
        'size': 'medium',
        'color': 'ink',
      }),
    ];
  final container = fixture.container();
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  final rig = TypingRig(tester, TypingServer(fixture), container);
  addTearDown(rig.chatFocus.dispose);
  await rig.open();
  return rig;
}

/// Runs [body] over an open pane, then closes the pane and answers what is still held, so no request outlives the test.
void typingTest(
  String name,
  Future<void> Function(TypingRig rig, Gate gate) body,
) => testWidgets(name, (tester) async {
  final rig = await openTyping(tester);
  final gate = Gate();
  await body(rig, gate);
  rig.server.reply = null;
  await rig.close();
  while (!gate.isEmpty) {
    gate.answer(201);
    await rig.settle();
  }
  expect(tester.takeException(), isNull);
});

/// Holds replies back one by one.
class Gate {
  final _waiting = <(SentText, Completer<int>)>[];

  Future<int> call(SentText request) {
    final reply = Completer<int>();
    _waiting.add((request, reply));
    return reply.future;
  }

  /// Answers the oldest held request about [id], else the one [at] that place in line.
  void answer(int status, {String? id, int at = 0}) {
    final index = id == null ? at : _waiting.indexWhere((w) => w.$1.id == id);
    _waiting.removeAt(index).$2.complete(status);
  }

  bool get isEmpty => _waiting.isEmpty;
  int get length => _waiting.length;

  /// Whether two requests about one object are held at once.
  bool get crowded =>
      {for (final (request, _) in _waiting) request.id}.length < length;
}
