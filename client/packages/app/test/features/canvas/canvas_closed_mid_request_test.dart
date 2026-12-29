// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A canvas closed while the server still owes an answer: what arrives after
/// must not reach the closed board.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' show AppLog, LogRecord, LogSink;
import 'package:slimm_app/src/features/canvas/screens/canvas_commit_queue.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_presence_geometry.dart';

import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/fake_api.dart';
import 'canvas_pane_harness.dart';

/// Holds every write, and the media slot read when asked, until [answer].
class _Server {
  _Server({this.holdSlots = false, this.failFirstWrite = false});

  final bool holdSlots;

  /// Answers the first write at once with a 503, so it is being retried.
  bool failFirstWrite;

  final _gate = Completer<int>();
  final held = Completer<void>();

  void answer(int status) => _gate.complete(status);

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    final slots = path.endsWith('/canvas/media-slots');
    if (request.method == 'GET' && !(slots && holdSlots)) {
      return jsonResponse(_read(path));
    }
    if (failFirstWrite) {
      failFirstWrite = false;
      return _refused(503);
    }
    if (!held.isCompleted) held.complete();
    final status = await _gate.future;
    if (status >= 300) return _refused(status);
    if (slots) {
      return jsonResponse({
        'slots': [
          {
            'kind': 'camera',
            'user_id': 'ada',
            'x': 0,
            'y': 0,
            'w': 100,
            'h': 100,
            'locked': false,
            'sent_to_back': false,
            'updated_at': 1,
          },
        ],
        'version': 1,
      });
    }
    return http.Response(
      jsonEncode(canvasObjectJson('s')),
      status,
      headers: {'content-type': 'application/json'},
    );
  }

  static http.Response _refused(int status) =>
      http.Response(jsonEncode({'error': 'no'}), status);

  Object _read(String path) {
    if (path.endsWith('/canvas/objects')) {
      return {
        'objects': [
          canvasObjectJson('a'),
          _note,
          canvasObjectJson('b', seq: 3),
        ],
        'has_more': false,
        'latest_seq': 3,
      };
    }
    if (path.endsWith('/canvas/ops')) {
      return {
        'ops': <Object>[],
        'latest_seq': 3,
        'has_more': false,
        'reset': false,
      };
    }
    if (path.endsWith('/canvas/media-slots')) return {'slots': <Object>[]};
    if (path.endsWith('/canvas/object-locks')) {
      return {'object_ids': <Object>[]};
    }
    return <Object>[];
  }

  static final _note = {
    ...canvasObjectJson('n', seq: 2),
    'kind': 'note',
    'x': 200.0,
    'w': 100.0,
    'h': 100.0,
    'props': {'text': 'hello', 'color': 'note'},
  };
}

/// What was logged, where a failure the canvas caught itself would otherwise hide.
class _Logged implements LogSink {
  final errors = <String>[];

  @override
  void write(LogRecord record) => errors.add('${record.error}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Runs [start] on an open canvas, closes it with the answer still owed,
  /// then lets the answer in. An error thrown by what follows fails the test.
  Future<void> closeMidway(
    _Server server,
    void Function(CanvasEngine engine) start, {
    required int status,
  }) async {
    final logged = _Logged();
    AppLog.install(logged);
    addTearDown(() => AppLog.install(null));
    final fixture = CanvasPaneFixture();
    final container = fixture.container(
      extraOverrides: [mockApiOverride(server.handle)],
    );
    addTearDown(() async {
      container.dispose();
      await fixture.events.close();
    });
    final sub = container.listen(canvasEngineProvider('c1'), (_, _) {});
    final engine = container.read(canvasEngineProvider('c1').notifier);
    engine.document.setViewport(const Size(1280, 720));
    await pumpEventQueue();
    start(engine);
    await server.held.future;

    sub.close();
    await container.pump();
    expect(engine.mounted, isFalse);
    server.answer(status);
    await pumpEventQueue();
    expect(logged.errors, everyElement(isNot(contains('disposed'))));
  }

  CanvasCommit stroke() =>
      CanvasCommit(id: 's', x: 0, y: 0, w: 10, h: 10, props: const {});

  test('a stroke whose save fails after the close', () async {
    await closeMidway(
      _Server(),
      (engine) => engine.commits.add(stroke()),
      status: 503,
    );
  });

  test('a stroke already being retried that lands after the close', () async {
    await closeMidway(
      _Server(failFirstWrite: true),
      (engine) => engine.commits.add(stroke()),
      status: 201,
    );
  });

  test('a restack refused after the close', () async {
    await closeMidway(
      _Server(),
      (engine) => unawaited(engine.ops.bringToFront('a')),
      status: 403,
    );
  });

  test('a move refused after the close', () async {
    await closeMidway(_Server(), (engine) {
      engine.ops.beginSelect(
        const Offset(250, 50),
        manageCanvas: true,
        selfId: 'me',
      );
      engine.ops.dragSelect(const Offset(350, 150), lockAspect: false);
      unawaited(engine.ops.endSelect());
    }, status: 403);
  });

  test('the tile layout arriving after the close', () async {
    await closeMidway(_Server(holdSlots: true), (_) {}, status: 200);
  });

  test('a tile move refused after the close', () async {
    await closeMidway(
      _Server(),
      (engine) => unawaited(
        engine.slotSync.commit(
          presenceTileKeyForSlot('camera', 'ada'),
          const Rect.fromLTWH(0, 0, 100, 100),
        ),
      ),
      status: 403,
    );
  });
}
