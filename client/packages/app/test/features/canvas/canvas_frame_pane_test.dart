// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Frames through the whole pane (decision 0145): the dock's Frame tool, placing one by dragging and
/// typing its title in place, and a frame dragged by its title strip taking what it holds along.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_frame_layer.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_note_in_place_support.dart';
import 'canvas_pane_harness.dart';

Map<String, dynamic> _frame(String id, Rect box, int seq) => {
  'id': id,
  'kind': 'frame',
  'z_index': seq,
  'x': box.left,
  'y': box.top,
  'w': box.width,
  'h': box.height,
  'props': {'title': 'Doing'},
  'author_id': 'me',
  'seq': seq,
  'created_at': 0,
};

Map<String, dynamic> _member(String id, double x, double y, int seq) => {
  ...canvasNoteJson(id, x: x, seq: seq),
  'y': y,
  'w': 120.0,
  'h': 60.0,
  'props': {'text': id, 'frame_id': 'f'},
};

/// Answers `ops/batch` like the server: every op accepted, the batches kept.
Future<CanvasPaneFixture> _open(
  WidgetTester tester,
  List<Map<String, dynamic>> batches, {
  bool frames = true,
  List<Map<String, dynamic>> objects = const [],
  Widget? below,
}) async {
  final fixture = CanvasPaneFixture();
  fixture.routes = (request) async {
    if (request.url.path == '/version') {
      return jsonResponse({
        'name': 'slim-m',
        'version': '0.118.0',
        'protocol': 1,
        'push_enabled': false,
        'invite_required': false,
        'claimed': true,
        'canvas_frames': frames,
      });
    }
    if (request.url.path.endsWith('/ops/batch')) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      batches.add(body);
      var seq = 100;
      return jsonResponse({
        'ops': [
          for (final op in body['ops'] as List<dynamic>)
            {
              'op': {
                'id': (op as Map<String, dynamic>)['id'],
                'seq': ++seq,
                'kind': op['kind'],
                'affected': 1,
                'created_at': 0,
              },
              'fresh': true,
            },
        ],
      });
    }
    return null;
  };
  fixture.objects = objects;
  final container = fixture.container();
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  await pumpCanvasPane(tester, container, tool: 'Pan', below: below);
  final document = surfaceDocument(tester);
  await waitUntil(
    tester,
    () =>
        document.liveFrameIds.length ==
        objects.where((o) => o['kind'] == 'frame').length,
  );
  return fixture;
}

Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final gesture = await tester.startGesture(
    screenFor(tester, from),
    kind: PointerDeviceKind.mouse,
  );
  const steps = 8;
  for (var i = 1; i <= steps; i++) {
    await gesture.moveTo(screenFor(tester, Offset.lerp(from, to, i / steps)!));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pump();
}

void main() {
  testWidgets(
    'the reply to a placed frame leaves the keyboard on a note typed since',
    (tester) async {
      final gate = Completer<void>();
      final fixture = await _open(tester, []);
      fixture.placeGate = gate;
      await waitUntil(
        tester,
        () => find.bySemanticsLabel('Frame').evaluate().isNotEmpty,
      );
      await tester.tap(find.bySemanticsLabel('Frame'));
      await tester.pump();
      await _drag(tester, const Offset(100, 100), const Offset(500, 400));
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pump();
      await clickWorld(tester, const Offset(700, 500));
      await pumpFrames(tester, frames: 15);
      await typeNote(tester, 'typing');

      gate.complete();
      await pumpFrames(tester, frames: 30);

      expect(surfaceDocument(tester).frameTitleEdit.value, isNull);
      expect(find.byKey(canvasFrameTitleFieldKey), findsNothing);
      expect(noteEditorRect, findsOneWidget);
    },
  );

  for (final (name, moveOn) in [
    (
      'another tool is picked',
      (WidgetTester tester) async {
        await tester.tap(find.bySemanticsLabel('Pen'));
      },
    ),
    (
      'the chat box is clicked',
      (WidgetTester tester) async {
        await tester.tap(find.byKey(const ValueKey('chat')));
      },
    ),
  ]) {
    testWidgets('a late frame reply opens no title once $name', (tester) async {
      final gate = Completer<void>();
      final fixture = await _open(
        tester,
        [],
        below: const Material(child: TextField(key: ValueKey('chat'))),
      );
      fixture.placeGate = gate;
      await waitUntil(
        tester,
        () => find.bySemanticsLabel('Frame').evaluate().isNotEmpty,
      );
      await tester.tap(find.bySemanticsLabel('Frame'));
      await tester.pump();
      await _drag(tester, const Offset(100, 100), const Offset(400, 300));
      await moveOn(tester);
      await tester.pump();

      gate.complete();
      await pumpFrames(tester, frames: 30);

      expect(surfaceDocument(tester).frameTitleEdit.value, isNull);
      expect(find.byKey(canvasFrameTitleFieldKey), findsNothing);
    });
  }

  testWidgets('the Frame tool is offered only by a server that has frames', (
    tester,
  ) async {
    await _open(tester, [], frames: false);
    expect(find.bySemanticsLabel('Frame'), findsNothing);
  });

  testWidgets(
    'dragging with the Frame tool places a frame of that size and opens its title',
    (tester) async {
      final batches = <Map<String, dynamic>>[];
      final fixture = await _open(tester, batches);
      await waitUntil(
        tester,
        () => find.bySemanticsLabel('Frame').evaluate().isNotEmpty,
      );
      await tester.tap(find.bySemanticsLabel('Frame'));
      await tester.pump();

      await _drag(tester, const Offset(100, 100), const Offset(500, 400));
      await waitUntil(
        tester,
        () => fixture.posted.any((p) => p['kind'] == 'frame'),
      );

      final placed = fixture.posted.singleWhere((p) => p['kind'] == 'frame');
      expect(
        Rect.fromLTWH(
          placed['x'] as double,
          placed['y'] as double,
          placed['w'] as double,
          placed['h'] as double,
        ),
        const Rect.fromLTWH(100, 100, 400, 300),
      );
      final document = surfaceDocument(tester);
      expect(document.selectedObjectId.value, placed['id']);
      await waitUntil(
        tester,
        () => find.byKey(canvasFrameTitleFieldKey).evaluate().isNotEmpty,
      );

      // The field sits on the frame's own title strip.
      final field = tester.getRect(find.byKey(canvasFrameTitleFieldKey));
      final origin = screenFor(tester, Offset.zero);
      expect(field.left, closeTo(origin.dx + 100, 0.5));
      expect(field.top, closeTo(origin.dy + 100, 0.5));
      expect(field.width, closeTo(400, 0.5));

      await tester.enterText(find.byKey(canvasFrameTitleFieldKey), 'Doing');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await waitUntil(tester, () => batches.isNotEmpty);
      final edit =
          (batches.single['ops'] as List<dynamic>).single
              as Map<String, dynamic>;
      expect(edit['kind'], 'edit');
      expect(edit['object_id'], placed['id']);
      expect(edit['props'], {'title': 'Doing'});
      expect(document.frameTitleOf(placed['id'] as String), 'Doing');
      expect(find.byKey(canvasFrameTitleFieldKey), findsNothing);
    },
  );

  testWidgets(
    'a frame dragged by its title strip takes its members along in one batch',
    (tester) async {
      final batches = <Map<String, dynamic>>[];
      await _open(
        tester,
        batches,
        objects: [
          _frame('f', const Rect.fromLTWH(100, 100, 400, 300), 1),
          _member('a', 140, 160, 2),
          _member('b', 300, 280, 3),
          {...canvasNoteJson('free', x: 600, seq: 4), 'w': 120.0, 'h': 60.0},
        ],
      );
      final document = surfaceDocument(tester);
      await waitUntil(
        tester,
        () => document.isAlive('b') && document.isAlive('free'),
      );
      expect(document.frameOf('a'), 'f');

      await _drag(tester, const Offset(450, 108), const Offset(550, 168));

      await waitUntil(tester, () => batches.isNotEmpty);
      final ops = (batches.single['ops'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect({for (final op in ops) op['object_id']}, {'f', 'a', 'b'});
      Rect boxOf(String id) {
        final b = document.objectBounds(id)!;
        return Rect.fromLTWH(b.x, b.y, b.w, b.h);
      }

      expect(boxOf('f'), const Rect.fromLTWH(200, 160, 400, 300));
      expect(boxOf('a'), const Rect.fromLTWH(240, 220, 120, 60));
      expect(boxOf('b'), const Rect.fromLTWH(400, 340, 120, 60));
      expect(boxOf('free'), const Rect.fromLTWH(600, 10, 120, 60));
    },
  );
}
