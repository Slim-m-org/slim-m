// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A new object lands in the frame its centre is over, the way a drop does (decision 0145).
library;

import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/canvas/screens/canvas_quick_placement.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

const _frame = CanvasStrokeInput(
  id: 'f',
  seq: 1,
  zIndex: 1,
  x: 100,
  y: 100,
  w: 600,
  h: 400,
  points: [],
  width: 0,
  colorKey: 'note',
  kind: CanvasObjectKind.frame,
  text: 'Doing',
);

class _Rig {
  _Rig() {
    final client = testApi((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      posted.add(body);
      return http.Response(
        jsonEncode({
          ...body,
          'z_index': 9,
          'seq': 9,
          'author_id': 'me',
          'created_at': 0,
        }),
        201,
        headers: {'content-type': 'application/json'},
      );
    });
    document
      ..setViewport(const Size(1200, 800))
      ..applyPlaced(_frame)
      ..refresh();
    placement = CanvasQuickPlacement(
      client: client,
      channelId: 'c1',
      document: document,
      timedOutUntil: () => null,
    );
  }

  final posted = <Map<String, dynamic>>[];
  final document = CanvasDocument();
  late final CanvasQuickPlacement placement;
}

void main() {
  test(
    'a note placed over a frame names it, and one beside it does not',
    () async {
      final rig = _Rig();

      await rig.placement.placeNote(
        const Offset(400, 300),
        'in',
        onError: (_) {},
      );
      await rig.placement.placeNote(
        const Offset(1000, 300),
        'out',
        onError: (_) {},
      );

      expect((rig.posted[0]['props'] as Map)['frame_id'], 'f');
      expect((rig.posted[1]['props'] as Map).containsKey('frame_id'), isFalse);
      expect(rig.document.frameOf(rig.posted[0]['id'] as String), 'f');
    },
  );

  test('a frame placed inside a frame is nested in it', () async {
    final rig = _Rig();

    await rig.placement.placeFrame(
      const Offset(400, 300),
      draggedSize: const Size(200, 150),
      onError: (_) {},
    );

    final placed = rig.posted.single;
    expect(placed['kind'], 'frame');
    expect((placed['props'] as Map)['frame_id'], 'f');
    expect(
      Rect.fromLTWH(
        placed['x'] as double,
        placed['y'] as double,
        placed['w'] as double,
        placed['h'] as double,
      ),
      const Rect.fromLTWH(300, 225, 200, 150),
    );
  });
}
