// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A pane with three notes and one connection, shared by the connection tests.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_edge_style.dart';

import '../../support/async_wait.dart';
import 'canvas_pane_harness.dart';

Map<String, dynamic> edgeNoteJson(String id, double x, double y, int seq) => {
  ...canvasNoteJson(id, x: x, seq: seq),
  'y': y,
  'w': 120.0,
  'h': 60.0,
};

Map<String, dynamic> edgeJson(String id, String from, String to, int seq) => {
  'id': id,
  'kind': 'edge',
  'z_index': seq,
  'x': 100.0,
  'y': 100.0,
  'w': 420.0,
  'h': 60.0,
  'props': {
    'from': {'object_id': from},
    'to': {'object_id': to},
    'arrow': 'end',
  },
  'author_id': 'me',
  'seq': seq,
  'created_at': 0,
};

Future<CanvasPaneFixture> openEdgePane(
  WidgetTester tester, {
  bool edges = true,
  List<Map<String, dynamic>> extra = const [],
}) async {
  final fixture = CanvasPaneFixture();
  fixture.routes = (request) async => request.url.path == '/version'
      ? jsonResponse({
          'name': 'slim-m',
          'version': '0.118.0',
          'protocol': 1,
          'push_enabled': false,
          'invite_required': false,
          'claimed': true,
          'canvas_edges': edges,
        })
      : null;
  fixture.objects = [
    edgeNoteJson('a', 100, 100, 1),
    edgeNoteJson('b', 400, 100, 2),
    edgeNoteJson('c', 400, 300, 3),
    edgeJson('e', 'a', 'b', 4),
    ...extra,
  ];
  final container = fixture.container();
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  await pumpCanvasPane(tester, container, tool: 'Pan');
  final document = surfaceDocument(tester);
  await waitUntil(
    tester,
    () => document.edges.isAlive('e') && document.isAlive('c'),
  );
  await waitUntil(
    tester,
    () => container.read(canvasEdgesSupportedProvider) == edges,
  );
  return fixture;
}

Future<void> dragOnBoard(
  WidgetTester tester,
  Offset from,
  Offset to, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  final gesture = await tester.startGesture(from, kind: kind);
  const steps = 8;
  for (var i = 1; i <= steps; i++) {
    await gesture.moveTo(Offset.lerp(from, to, i / steps)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pump();
}

Offset onScreen(WidgetTester tester, Offset world) => screenFor(tester, world);
