// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A copy of an object on the board says what the server was given for it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/providers/canvas_object_copies.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_object_inputs.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

const _style = {
  'fill': 'amber',
  'fill_opacity': 0.5,
  'color': '#112233',
  'size': 'large',
};

const _props = <String, Map<String, dynamic>>{
  'stroke': {
    'points': [0.0, 0.0, 12.5, 40.0],
    'width': 4.0,
    'color': 'annotation',
    'group': 'g1',
  },
  'image': {'attachment': 'a1'},
  'note': {'text': 'one', 'font_size': 18.0, ..._style},
  'shape': {'shape': 'arrow', 'flip_x': true, 'flip_y': true},
  'text': {'text': 'one', 'size': 'large', 'color': 'ink'},
  'emoji': {'emoji': 'wave'},
  'frame': {'title': 'Plan', ..._style},
  api.canvasModuleTileKind: {'module_id': 'dice', 'tile': 'board'},
};

void main() {
  for (final MapEntry(key: kind, value: props) in _props.entries) {
    test(kind, () {
      final placed = api.CanvasObject(
        id: 'a',
        kind: kind,
        zIndex: 3,
        x: 10,
        y: 20,
        w: 100,
        h: 50,
        props: {...props, 'frame_id': 'f1'},
        authorId: 'me',
        seq: 7,
        createdAt: 0,
      );
      final document = CanvasDocument()
        ..applyPlaced(canvasStrokeInputFrom(placed)!)
        ..moveObject('a', 30, 40, 100, 50);

      final copy = canvasObjectCopy(document, 'a')!;
      expect((copy.id, copy.kind, copy.authorId), ('a', kind, 'me'));
      expect((copy.x, copy.y, copy.w, copy.h), (30, 40, 100, 50));
      expect(copy.props, placed.props);
    });
  }

  test('an object that is not on the board has none', () {
    final document = CanvasDocument()..removeObject('a');
    expect(canvasObjectCopy(document, 'a'), isNull);
  });
}
