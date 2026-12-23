// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the typed-text tests share: a pane over two notes and a text box, and the keys and clicks that type into them.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_text_props.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_sync.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_pane_harness.dart';
import 'canvas_typing_server.dart';

export 'canvas_typing_server.dart';

const noteX = Offset(200, 150);
const noteY = Offset(600, 150);
const boxT = Offset(200, 420);
const emptyBoard = Offset(700, 500);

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

  /// Selects what is at [world] and deletes it with the keyboard.
  Future<void> delete(Offset world) async {
    await tester.pump(const Duration(milliseconds: 600));
    await click(world);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle();
  }

  final engine = canvasEngineProvider('c1');
  CanvasOpsController get ops => container.read(engine.notifier).ops;
  CanvasSync get sync => container.read(engine.notifier).sync;

  /// Clicks the box before the first line of note [id].
  Future<void> tick(String id) async {
    await tester.pump(const Duration(milliseconds: 600));
    final box = document.objectBounds(id);
    if (box == null) return;
    final (:x, :y, w: _, h: _) = box;
    await click(
      Offset(x, y) + const Offset(noteWorldPad + 6, noteWorldPad + 8),
    );
    await settle();
  }

  /// Clears the board from the dock's menu.
  Future<void> clear() async {
    for (final item in [
      find.bySemanticsLabel('More canvas actions'),
      find.text('Clear canvas'),
      find.text('Clear canvas').last,
    ]) {
      await tester.tap(item);
      await pumpFrames(tester);
    }
  }

  /// Types [text] as a new text box on empty board and leaves it.
  Future<void> newBox(String text) async {
    await doubleClick(emptyBoard);
    await type(text);
    await commit();
  }

  /// A new box that landed, whose answers do not come; returns its id.
  Future<String> landUnheard(String text) async {
    server.answered = (_) => false;
    await newBox(text);
    return server.sent.last.id;
  }

  /// Every try is lost from here on, for longer than any is made.
  Future<void> outlast() async {
    server.reply = (_) => TypingServer.unheard;
    await wait();
  }

  /// Lets every request be tried again until it is answered or given up.
  Future<void> wait() async {
    await tester.pump(const Duration(seconds: 12));
    await settle();
  }

  /// Lets time pass until [change] is through; false when it takes far too long.
  Future<bool> ends(Future<void> change) async {
    var done = false;
    unawaited(change.whenComplete(() => done = true));
    await settle();
    for (var i = 0; !done && i < 40; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await settle();
    return done;
  }

  String? get error => container.read(engine).error;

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

  /// The text of [id] as the board draws it.
  String? shown(String id) =>
      document.noteTextOf(id) ?? document.textBoxOf(id)?.text;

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
  final fixture = CanvasPaneFixture(mePermissions: Perm.manageCanvas)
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

/// A text box's content as the editor saves it.
CanvasTextProps textProps(String text) =>
    CanvasTextProps(text: text, size: 'medium', colorKey: 'ink');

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

/// Lets the platform answer the text fields, which hold on to a closed pane until it does; a test's clock never does so by itself.
Future<void> letPlatformAnswer(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pump();
}

/// A number from the environment, for running other seeds than the usual ones.
int seedEnv(String name, int fallback) =>
    int.tryParse(Platform.environment[name] ?? '') ?? fallback;
