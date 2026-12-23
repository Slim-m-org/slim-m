// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Deleting or undoing a stroke that is still being saved goes through the
/// placement queue, as the eraser does: a stroke not yet sent is cancelled, a
/// stroke in flight is removed once it lands, and nothing is left on the
/// server that the author no longer sees.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/screens/canvas_commit_queue.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_sync.dart'
    show canvasStrokeInputFrom;
import 'package:slimm_voice_canvas/voice_canvas.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import '../../support/canvas_purge_fake.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

CanvasStrokeInput _stroke(String id) => CanvasStrokeInput(
  id: id,
  seq: 0,
  zIndex: 1,
  x: 100,
  y: 100,
  w: 40,
  h: 0,
  points: const [0, 0, 40, 0],
  width: 4,
  colorKey: 'annotation',
  authorId: 'me',
);

CanvasCommit _commit(String id) => CanvasCommit(
  id: id,
  x: 100,
  y: 100,
  w: 40,
  h: 0,
  props: const {
    'points': [0.0, 0.0, 40.0, 0.0],
  },
);

/// A tiny server: a placement waits on its own gate, a remove 404s for an id
/// the server has not received.
class _Harness {
  _Harness() {
    final client = testApi(
      (request) async {
        if (isPurge(request)) return fakePurge(request, serverObjects);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.url.path.endsWith('/canvas/objects')) {
          final id = body['id'] as String;
          placeRequests.add(id);
          await placeGate.future;
          serverObjects.add(id);
          return _json({
            ...body,
            'z_index': 1,
            'author_id': 'me',
            'seq': 9,
            'created_at': 0,
          });
        }
        if (refuseRemove) return _json({'error': 'no'}, 403);
        final ids = body['kind'] == 'restore'
            ? <String>[]
            : (body['object_ids'] as List).cast<String>();
        if (ids.isEmpty) serverObjects.addAll(removedBy[body['target_op']]!);
        if (ids.any((id) => !serverObjects.contains(id))) {
          return _json({'error': 'not found'}, 404);
        }
        serverObjects.removeAll(ids);
        removedBy[body['id'] as String] = ids;
        return _json({
          'op': {
            'id': body['id'],
            'seq': 10,
            'kind': 'remove',
            'affected': ids.length,
            'created_at': 0,
          },
          'fresh': true,
        });
      },
      session: api.SessionStore(
        tokens: const api.TokenPair(
          userId: 'me',
          accessToken: 'access',
          refreshToken: 'refresh',
          accessExpiresAt: 0,
        ),
      ),
    );
    commits = CanvasCommitQueue(
      client: client,
      channelId: 'c1',
      onPlaced: (object) {
        final input = canvasStrokeInputFrom(object);
        if (input != null) {
          document
            ..applyPlaced(input)
            ..refresh();
        }
      },
      onFailed: (_, _) {},
      onRemoved: (_) {},
      onEraseOnConfirm: (id) => unawaited(ops.eraseOnConfirm(id)),
      timedOutUntil: () => null,
    );
    ops = CanvasOpsController(
      channelId: 'c1',
      client: client,
      document: document,
      commits: commits,
      onError: errors.add,
    );
  }

  final CanvasDocument document = CanvasDocument()
    ..setViewport(const Size(800, 600));
  late final CanvasCommitQueue commits;
  late final CanvasOpsController ops;
  final List<String> errors = [];
  final List<String> placeRequests = [];
  final Set<String> serverObjects = {};
  final Map<String, List<String>> removedBy = {};
  bool refuseRemove = false;
  Completer<void> placeGate = Completer<void>();

  void addPending(String id) {
    document
      ..applyPlaced(_stroke(id))
      ..refresh();
    commits.add(_commit(id));
  }

  /// An object the server has, drawn as a step of its own.
  void addLanded(String id) {
    serverObjects.add(id);
    document
      ..applyPlaced(_stroke(id))
      ..refresh();
    ops.recordDraw([id]);
  }

  Future<void> landPlacements() async {
    if (!placeGate.isCompleted) placeGate.complete();
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  test('deleting the stroke in flight removes it once it lands', () async {
    final h = _Harness()..addPending('s');
    await pumpEventQueue();

    await h.ops.deleteSelected('s');
    await h.landPlacements();

    expect(h.errors, isEmpty);
    expect(h.document.isAlive('s'), isFalse);
    expect(h.serverObjects, isNot(contains('s')));
  });

  test('deleting a stroke not yet sent never sends it', () async {
    final h = _Harness()
      ..addPending('first')
      ..addPending('second');
    await pumpEventQueue();

    await h.ops.deleteSelected('second');
    await h.landPlacements();

    expect(h.errors, isEmpty);
    expect(h.placeRequests, ['first']);
    expect(h.serverObjects, isNot(contains('second')));
    expect(h.document.isAlive('second'), isFalse);
  });

  test(
    'deleting a landed object deletes it for good and keeps an undo',
    () async {
      final h = _Harness();
      h.serverObjects.add('a');
      h.document
        ..applyPlaced(_stroke('a'))
        ..refresh();

      await h.ops.deleteSelected('a');

      expect(h.errors, isEmpty);
      expect(h.serverObjects, isNot(contains('a')));
      expect(h.ops.canUndo, isTrue);
    },
  );

  test(
    'undo takes only the stroke still being saved, and redo draws it again',
    () async {
      final h = _Harness()
        ..addLanded('box')
        ..addPending('s');
      h.ops.recordDraw(['s']);
      await pumpEventQueue();

      await h.ops.undo();
      expect(h.document.isAlive('box'), isTrue);
      expect(h.document.isAlive('s'), isFalse);
      await h.landPlacements();
      expect(h.serverObjects, {'box'});

      await h.ops.redo();
      expect(h.document.objectCount.value, 2);
      await h.landPlacements();
      expect(h.serverObjects, {'box', h.placeRequests.last});

      await h.ops.undo();
      expect(h.serverObjects, {'box'});
      expect(h.document.isAlive('box'), isTrue);
      expect(h.errors, isEmpty);
    },
  );

  test('undo and redo of a mark saved in part keep all of it', () async {
    final h = _Harness()
      ..addLanded('box')
      ..addLanded('landed')
      ..addPending('sending')
      ..addPending('waiting');
    h.ops.recordDraw(['landed', 'sending', 'waiting']);
    await pumpEventQueue();

    await h.ops.undo();
    await h.landPlacements();
    expect(h.serverObjects, {'box'});
    expect(h.placeRequests, ['sending']);

    await h.ops.redo();
    await h.landPlacements();
    expect(h.serverObjects, hasLength(4));
    expect(h.serverObjects, containsAll(['box', 'landed']));

    await h.ops.undo();
    await h.landPlacements();
    expect(h.serverObjects, {'box'});
    expect(h.document.isAlive('box'), isTrue);
    expect(h.errors, isEmpty);
  });

  test('a stroke whose undo failed in part is still drawn again', () async {
    final h = _Harness()
      ..addLanded('landed')
      ..addPending('sending')
      ..addPending('waiting');
    h.ops.recordDraw(['landed', 'waiting']);
    await pumpEventQueue();

    h.refuseRemove = true;
    await h.ops.undo();
    expect(h.errors, hasLength(1));
    h.refuseRemove = false;
    await h.ops.undo();
    await h.ops.redo();
    await h.landPlacements();
    expect(h.serverObjects, hasLength(3));
    expect(h.serverObjects, containsAll(['landed', 'sending']));
  });
}
