// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Frames (decision 0145) on the ops controller: a drop sets or clears membership, a frame drags with
/// everything it holds as one batch and one undo step, and delete and remove-frame follow the rules.
library;

import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/canvas_ops_rig.dart';

CanvasStrokeInput _frame(
  String id,
  Rect box, {
  String? inFrame,
  String author = 'me',
}) => CanvasStrokeInput(
  id: id,
  seq: 1,
  zIndex: 1,
  x: box.left,
  y: box.top,
  w: box.width,
  h: box.height,
  points: const [],
  width: 0,
  colorKey: 'note',
  authorId: author,
  kind: CanvasObjectKind.frame,
  text: id,
  frameId: inFrame,
);

CanvasStrokeInput _note(
  String id,
  Rect box, {
  String? inFrame,
  String author = 'me',
}) => CanvasStrokeInput(
  id: id,
  seq: 2,
  zIndex: 5,
  x: box.left,
  y: box.top,
  w: box.width,
  h: box.height,
  points: const [],
  width: 0,
  colorKey: 'note',
  authorId: author,
  kind: CanvasObjectKind.note,
  text: id,
  frameId: inFrame,
);

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

/// A board with a fake server: every request is kept, a batch answers each op, a purge answers the row it deleted.
class _Rig {
  _Rig({Set<String> locked = const {}}) {
    final client = testApi((request) async {
      final path = request.url.path;
      final body = request.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(request.body) as Map<String, dynamic>;
      calls.add((request.method, path, body));
      if (request.method == 'DELETE') {
        final id = path.split('/').last;
        return _json(_row(id));
      }
      if (path.endsWith('/ops/batch')) {
        return _json({
          'ops': [
            for (final op in body['ops'] as List<dynamic>)
              {
                'op': {
                  'id': (op as Map<String, dynamic>)['id'],
                  'seq': ++_seq,
                  'kind': op['kind'],
                  'affected': 1,
                  'created_at': 0,
                },
                'fresh': true,
              },
          ],
        });
      }
      if (path.endsWith('/canvas/objects')) {
        return _json({
          ..._rowOf(body),
          'seq': ++_seq,
          'z_index': 99,
          'author_id': 'me',
          'created_at': 0,
        }, 201);
      }
      return acceptedOp(n: ++_seq, kind: body['kind'], affected: 1);
    });
    ops = CanvasOpsController(
      channelId: 'c1',
      client: client,
      document: document,
      commits: plainCommitQueue(client),
      onError: errors.add,
      isLocked: locked.contains,
    );
    document.setViewport(const Size(1200, 800));
  }

  final calls = <(String, String, Map<String, dynamic>)>[];
  final errors = <String>[];
  final document = CanvasDocument();
  late final CanvasOpsController ops;
  int _seq = 0;

  /// What a purge answers for [id]: the row as it was placed, since the board has already let go of it.
  Map<String, dynamic> _row(String id) => _rows[id]!;

  final _rows = <String, Map<String, dynamic>>{};

  Map<String, dynamic> _rowOf(Map<String, dynamic> placed) => {
    'id': placed['id'],
    'kind': placed['kind'],
    'x': placed['x'],
    'y': placed['y'],
    'w': placed['w'],
    'h': placed['h'],
    'props': placed['props'],
  };

  void put(CanvasStrokeInput input) {
    _rows[input.id] = {
      'id': input.id,
      'kind': input.kind == CanvasObjectKind.frame ? 'frame' : 'note',
      'z_index': 1,
      'x': input.x,
      'y': input.y,
      'w': input.w,
      'h': input.h,
      'props': {
        if (input.kind == CanvasObjectKind.frame)
          'title': input.id
        else
          'text': input.id,
        'frame_id': ?input.frameId,
      },
      'author_id': 'me',
      'seq': 3,
      'created_at': 0,
    };
    document
      ..applyPlaced(input)
      ..refresh();
  }

  /// The batches sent, as lists of `kind:object` strings.
  List<List<String>> get batches => [
    for (final call in calls)
      if (call.$2.endsWith('/ops/batch'))
        [
          for (final op in call.$3['ops'] as List<dynamic>)
            '${(op as Map<String, dynamic>)['kind']}:${op['object_id'] ?? (op['object_ids'] as List<dynamic>?)?.join(',')}',
        ],
  ];

  /// Presses [id], drags the pointer by [by] and lifts.
  Future<void> drag(String id, Offset by, {Offset? from}) async {
    final box = document.objectBounds(id)!;
    final start = from ?? Offset(box.x + box.w / 2, box.y + box.h / 2);
    ops.beginSelect(start, manageCanvas: false, selfId: 'me');
    ops.dragSelect(start + by, lockAspect: false);
    await ops.endSelect();
  }

  Rect boxOf(String id) {
    final b = document.objectBounds(id)!;
    return Rect.fromLTWH(b.x, b.y, b.w, b.h);
  }
}

void main() {
  const outer = Rect.fromLTWH(0, 0, 600, 400);
  const inner = Rect.fromLTWH(40, 80, 300, 200);
  const inInner = Rect.fromLTWH(60, 120, 100, 60);

  test(
    'dropping a note inside a frame moves it and sets its frame in one batch',
    () async {
      final rig = _Rig()
        ..put(_frame('f', outer))
        ..put(_note('n', const Rect.fromLTWH(700, 100, 100, 60)));

      await rig.drag('n', const Offset(-500, 50));

      expect(rig.boxOf('n'), const Rect.fromLTWH(200, 150, 100, 60));
      expect(rig.document.frameOf('n'), 'f');
      expect(rig.batches, [
        ['move:n', 'edit:n'],
      ]);
      expect(rig.calls.single.$3['ops'][1]['props'], {'frame_id': 'f'});
    },
  );

  test(
    'the frame under a dragged note is outlined and the outline ends with the drag',
    () async {
      final rig = _Rig()
        ..put(_frame('f', outer))
        ..put(_note('n', const Rect.fromLTWH(700, 100, 100, 60)));
      rig.ops.beginSelect(
        const Offset(706, 106),
        manageCanvas: false,
        selfId: 'me',
      );

      rig.ops.dragSelect(const Offset(206, 156), lockAspect: false);
      expect(rig.document.dropTargetFrameId.value, 'f');
      rig.ops.dragSelect(const Offset(806, 156), lockAspect: false);
      expect(rig.document.dropTargetFrameId.value, isNull);
      rig.ops.dragSelect(const Offset(206, 156), lockAspect: false);
      await rig.ops.endSelect();
      expect(rig.document.dropTargetFrameId.value, isNull);
    },
  );

  test(
    'dragging a note out of its frame clears the frame, and within it changes nothing',
    () async {
      final rig = _Rig()
        ..put(_frame('f', outer))
        ..put(_note('n', inInner, inFrame: 'f'));

      await rig.drag('n', const Offset(40, 20));
      expect(rig.document.frameOf('n'), 'f');
      expect(
        rig.batches,
        isEmpty,
        reason: 'a move inside its frame is the plain move',
      );
      rig.calls.clear();

      await rig.drag('n', const Offset(900, 0));
      expect(rig.document.frameOf('n'), isNull);
      expect(rig.batches.single, ['move:n', 'edit:n']);
      expect(rig.calls.single.$3['ops'][1]['props'], {'frame_id': null});
    },
  );

  test(
    'a note dropped into a nested frame lands in the innermost one',
    () async {
      final rig = _Rig()
        ..put(_frame('outer', outer))
        ..put(_frame('inner', inner, inFrame: 'outer'))
        ..put(_note('n', const Rect.fromLTWH(700, 100, 100, 60)));

      await rig.drag('n', const Offset(-600, 100));

      expect(rig.boxOf('n').center, const Offset(150, 230));
      expect(rig.document.frameOf('n'), 'inner');
    },
  );

  test(
    'dragging a frame moves exactly what it holds, nested frames too, in one batch',
    () async {
      final rig = _Rig()
        ..put(_frame('outer', outer))
        ..put(_frame('inner', inner, inFrame: 'outer'))
        ..put(_note('a', inInner, inFrame: 'inner'))
        ..put(
          _note('b', const Rect.fromLTWH(400, 300, 100, 60), inFrame: 'outer'),
        )
        ..put(_note('free', const Rect.fromLTWH(800, 100, 100, 60)));
      final before = {
        for (final id in ['outer', 'inner', 'a', 'b', 'free'])
          id: rig.boxOf(id),
      };

      await rig.drag(
        'outer',
        const Offset(120, 70),
        from: const Offset(300, 6),
      );

      for (final id in ['outer', 'inner', 'a', 'b']) {
        expect(
          rig.boxOf(id),
          before[id]!.shift(const Offset(120, 70)),
          reason: id,
        );
      }
      expect(rig.boxOf('free'), before['free']);
      expect(rig.batches.single.toSet(), {
        'move:outer',
        'move:inner',
        'move:a',
        'move:b',
      });
      expect(
        rig.batches.single.length,
        4,
        reason: 'no edit: the frame stays where it was',
      );
    },
  );

  test(
    'a cancelled frame drag ends the watchers preview where the frame was',
    () {
      final rig = _Rig()
        ..put(_frame('f', outer))
        ..put(_note('a', inInner, inFrame: 'f'));
      rig.ops.beginSelect(
        const Offset(300, 6),
        manageCanvas: false,
        selfId: 'me',
      );
      rig.ops.dragSelect(const Offset(420, 76), lockAspect: false);
      expect(rig.ops.activeMove!.box.x, outer.left + 120);

      final ended = rig.ops.cancelSelect();

      expect(ended?.id, 'f');
      expect(ended?.box, (
        x: outer.left,
        y: outer.top,
        w: outer.width,
        h: outer.height,
      ));
    },
  );

  test(
    'one undo puts the frame and its members back, and redo moves them again',
    () async {
      final rig = _Rig()
        ..put(_frame('f', outer))
        ..put(_note('n', inInner, inFrame: 'f'));
      final before = {'f': rig.boxOf('f'), 'n': rig.boxOf('n')};

      await rig.drag('f', const Offset(100, 50), from: const Offset(300, 6));
      expect(rig.boxOf('n'), before['n']!.shift(const Offset(100, 50)));
      await rig.ops.undo();

      expect(rig.boxOf('f'), before['f']);
      expect(rig.boxOf('n'), before['n']);
      expect(rig.batches.length, 2, reason: 'one batch to move, one to undo');
      await rig.ops.redo();
      expect(rig.boxOf('f'), before['f']!.shift(const Offset(100, 50)));
      expect(rig.boxOf('n'), before['n']!.shift(const Offset(100, 50)));
      expect(rig.batches.length, 3);
    },
  );

  test(
    'a frame is not dropped into what it holds, and nesting it clears nothing else',
    () async {
      final rig = _Rig()
        ..put(_frame('outer', outer))
        ..put(_frame('inner', inner, inFrame: 'outer'));

      await rig.drag('outer', const Offset(0, 0), from: const Offset(300, 6));
      rig.ops.beginSelect(
        const Offset(300, 6),
        manageCanvas: false,
        selfId: 'me',
      );
      rig.ops.dragSelect(const Offset(190, 156), lockAspect: false);
      expect(rig.document.dropTargetFrameId.value, isNull);
      await rig.ops.endSelect();

      expect(rig.document.frameOf('outer'), isNull);
      expect(rig.document.frameOf('inner'), 'outer');
    },
  );

  test(
    'dragging a frame with a locked or foreign member refuses and sends nothing',
    () async {
      final rig = _Rig(locked: {'n'})
        ..put(_frame('f', outer))
        ..put(_note('n', inInner, inFrame: 'f'));
      final before = rig.boxOf('f');

      await rig.drag('f', const Offset(100, 50), from: const Offset(300, 6));

      expect(rig.boxOf('f'), before);
      expect(rig.calls, isEmpty);
      expect(rig.errors, hasLength(1));
    },
  );

  test(
    'deleting a frame deletes what it holds as one undo step that restores the nesting',
    () async {
      final rig = _Rig()
        ..put(_frame('outer', outer))
        ..put(_frame('inner', inner, inFrame: 'outer'))
        ..put(_note('a', inInner, inFrame: 'inner'))
        ..put(_note('free', const Rect.fromLTWH(800, 100, 100, 60)));

      await rig.ops.deleteSelected('outer', selfId: 'me');

      final deleted = [
        for (final call in rig.calls)
          if (call.$1 == 'DELETE') call.$2.split('/').last,
      ];
      expect(deleted.toSet(), {'outer', 'inner', 'a'});
      expect(rig.document.isAlive('free'), isTrue);

      rig.calls.clear();
      await rig.ops.undo();

      final placed = [
        for (final call in rig.calls)
          if (call.$1 == 'POST') call.$3,
      ];
      expect(placed.length, 3);
      final byTitle = {
        for (final p in placed)
          (p['props'] as Map)['title'] ?? (p['props'] as Map)['text']: p,
      };
      final newOuter = byTitle['outer']!['id'];
      final newInner = byTitle['inner']!['id'];
      expect(
        placed.first['kind'],
        'frame',
        reason: 'a frame is placed before what it holds',
      );
      expect(
        (byTitle['outer']!['props'] as Map).containsKey('frame_id'),
        isFalse,
      );
      expect((byTitle['inner']!['props'] as Map)['frame_id'], newOuter);
      expect((byTitle['a']!['props'] as Map)['frame_id'], newInner);
    },
  );

  test(
    'removing only the frame releases its members into the frame around it',
    () async {
      final rig = _Rig()
        ..put(_frame('outer', outer))
        ..put(_frame('inner', inner, inFrame: 'outer'))
        ..put(_note('a', inInner, inFrame: 'inner'));
      final before = rig.boxOf('a');

      final removed = await rig.ops.frames.removeFrame('inner');

      expect(removed, isTrue);
      expect(rig.document.isAlive('inner'), isFalse);
      expect(rig.document.frameOf('a'), 'outer');
      expect(rig.boxOf('a'), before);
      expect(rig.batches.single, ['edit:a', 'remove:inner']);

      rig.calls.clear();
      await rig.ops.undo();
      final kinds = [for (final call in rig.calls) call.$3['kind'] ?? 'batch'];
      expect(kinds, ['restore', 'batch']);
      expect(rig.batches.single, ['edit:a']);
      // The restore's live event brings the frame back, and the member is in it again.
      rig.document.forgetRemoved(['inner']);
      rig.put(_frame('inner', inner, inFrame: 'outer'));
      expect(rig.document.frameOf('a'), 'inner');
    },
  );

  test(
    'renaming a frame sends one edit and undo writes the old title back',
    () async {
      final rig = _Rig()..put(_frame('f', outer));

      expect(await rig.ops.frames.rename('f', 'Doing'), isTrue);
      expect(rig.document.frameTitleOf('f'), 'Doing');
      expect(rig.calls.single.$3['ops'][0]['props'], {'title': 'Doing'});

      await rig.ops.undo();
      expect(rig.document.frameTitleOf('f'), 'f');
      expect(rig.calls.last.$3['ops'][0]['props'], {'title': 'f'});
    },
  );

  test(
    'a finger first press on an unselected frame only selects it, and the next one picks it up',
    () {
      final rig = _Rig()
        ..put(_frame('f', outer))
        ..put(_note('n', inInner, inFrame: 'f'));
      const onTitle = Offset(300, 6);

      rig.ops.beginSelect(
        onTitle,
        manageCanvas: false,
        selfId: 'me',
        touch: true,
        selectOnly: true,
      );
      expect(rig.document.selectedObjectId.value, 'f');
      expect(rig.ops.activeMove, isNull, reason: 'a touch drag pans first');

      rig.ops.beginSelect(
        onTitle,
        manageCanvas: false,
        selfId: 'me',
        touch: true,
        selectOnly: true,
      );
      expect(rig.ops.activeMove?.id, 'f');
    },
  );

  test(
    'undoing a delete that listed a member before its frame still places the frame first',
    () async {
      final rig = _Rig()
        ..put(_frame('outer', outer))
        ..put(_frame('inner', inner, inFrame: 'outer'))
        ..put(_note('a', inInner, inFrame: 'inner'));

      await rig.ops.deleteObjects(['a', 'inner'], selfId: 'me');
      rig.calls.clear();
      await rig.ops.undo();

      final placed = [
        for (final call in rig.calls)
          if (call.$1 == 'POST') call.$3,
      ];
      expect(placed.map((p) => p['kind']), ['frame', 'note']);
      final props = placed.last['props'] as Map;
      expect(props['frame_id'], placed.first['id']);
      expect(
        (placed.first['props'] as Map)['frame_id'],
        'outer',
        reason: 'a frame that was never deleted is still the one around it',
      );
    },
  );
}
