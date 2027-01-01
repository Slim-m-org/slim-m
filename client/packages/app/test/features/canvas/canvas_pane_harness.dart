// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shared fixtures for the two suites that pump a [CanvasPane]: its fetch,
/// live-frame and drag behaviour (`canvas_pane_test.dart`) and its erase,
/// undo and clear controls (`canvas_pane_ops_test.dart`).
///
/// Not a `_test.dart` file, so `flutter test` does not try to run it. It
/// exists because both suites need the same fake canvas API, the same
/// signed-in session and the same way to pump the pane, none of which
/// either suite is actually about.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_pane.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';
import '../../support/fake_sync.dart';
import '../../support/fake_api.dart';

const testTokens = api.TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Map<String, dynamic> canvasObjectJson(
  String id, {
  double x = 10,
  int seq = 1,
  String authorId = 'me',
}) => {
  'id': id,
  'kind': 'stroke',
  'z_index': seq,
  'x': x,
  'y': 10.0,
  'w': 20.0,
  'h': 20.0,
  'props': {
    'points': [0.0, 0.0, 20.0, 20.0],
    'width': 3.0,
    'color': 'annotation',
  },
  'author_id': authorId,
  'seq': seq,
  'created_at': 0,
};

Map<String, dynamic> canvasImageJson(
  String id, {
  double x = 10,
  int seq = 1,
  String authorId = 'me',
}) => {
  'id': id,
  'kind': 'image',
  'z_index': seq,
  'x': x,
  'y': 10.0,
  'w': 20.0,
  'h': 20.0,
  'props': {'attachment': 'sha-$id', 'content_type': 'image/png'},
  'author_id': authorId,
  'seq': seq,
  'created_at': 0,
};

Map<String, dynamic> canvasNoteJson(
  String id, {
  double x = 10,
  int seq = 1,
  String authorId = 'me',
  String text = 'a note',
}) => {
  'id': id,
  'kind': 'note',
  'z_index': seq,
  'x': x,
  'y': 10.0,
  'w': 20.0,
  'h': 20.0,
  'props': {'text': text},
  'author_id': authorId,
  'seq': seq,
  'created_at': 0,
};

/// A 1x1 transparent PNG: real bytes, so a hydration fetch decodes rather
/// than throwing. Public so other suites pumping a real canvas (rather than
/// this file's own fixture) can serve the identical bytes.
final canvasPngFixture = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  ),
);

http.Response jsonResponse(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

class CanvasPaneFixture {
  CanvasPaneFixture({
    this.viewportStatus = 200,
    this.viewportCode,
    this.hasMore = false,
    this.mePermissions = 0,
    int? channelPermissions,
    this.opsPostStatus = 201,
    this.placeStatus = 201,
    this.attachmentFetchStatus = 200,
    this.attachmentUploadStatus = 200,
    this.placeDelay = Duration.zero,
  }) : channelPermissions = channelPermissions ?? mePermissions {
    // A read answered after a frame names a head at least that high, as the server's would.
    events.stream.listen((event) {
      final seq = switch (event) {
        api.CanvasObjectPlaced(:final seq) => seq,
        api.CanvasObjectsRemoved(:final seq) => seq,
        api.CanvasObjectsRestored(:final seq) => seq,
        api.CanvasCleared(:final seq) => seq,
        api.CanvasObjectMoved(:final seq) => seq,
        api.CanvasObjectReordered(:final seq) => seq,
        api.CanvasObjectEdited(:final seq) => seq,
        _ => 0,
      };
      if (seq > _eventHead) _eventHead = seq;
    });
  }

  int _eventHead = 0;

  final StreamController<api.ServerEvent> events =
      StreamController<api.ServerEvent>.broadcast();

  int viewportStatus;

  /// The stable `code` the viewport refusal carries, such as `canvas_off`.
  String? viewportCode;
  final bool hasMore;

  /// The status `POST .../canvas/ops` answers with, so a test can drive the
  /// controller's failure path (a revert) without a real server refusal.
  final int opsPostStatus;

  /// The status `POST .../canvas/objects` (a plain stroke, note, shape or
  /// image placement) answers with - the sibling of [opsPostStatus] for the
  /// `place` route rather than the op-stream one, so a test can drive a
  /// refused draw (403 forbidden, timeout freeze; 409 channel full) without
  /// a real server refusal.
  final int placeStatus;

  /// How long a placement waits before it is answered, so a test can act while the request is in flight.
  final Duration placeDelay;

  /// The status `GET .../attachments/{id}` answers with. 200 serves a real
  /// decodable PNG, so a test can prove an image object placed by anyone
  /// other than this client ends up hydrated; any other value drives the
  /// hydrator's own failure-placeholder path.
  final int attachmentFetchStatus;

  /// The status `POST /attachments` answers with, so a test can drive a refused
  /// upload (413 too big, 507 no storage) from a paste.
  final int attachmentUploadStatus;

  /// Every `GET .../attachments/{id}` the pane's image hydrator sent.
  int attachmentFetches = 0;

  /// Every `POST /attachments` the pane sent.
  int attachmentUploads = 0;
  final attachmentUploadChannels = <String?>[];

  /// The signed-in member's own permission bitmask, as `GET /me` answers it.
  final int mePermissions;

  /// What `GET /channels/{channelId}/permissions` answers - defaults to
  /// [mePermissions], but a test proving the per-channel gate (rather than
  /// the deployment-wide one) drives the canvas menu passes a different
  /// value here to make the two genuinely disagree.
  int channelPermissions;
  final List<Map<String, dynamic>> posted = [];

  /// When set, a placement POST is recorded but its reply waits on this.
  Completer<void>? placeGate;

  /// When set, a refused placement (see [placeStatus]) answers only once this completes.
  Completer<void>? refuseGate;
  List<Map<String, dynamic>> objects = [];

  /// Every `GET .../canvas/objects` the pane sent, in order. A count rather
  /// than a bare int so a test can tell "one, twice as many as needed" from
  /// "the same fetch racing itself and never stopping".
  int viewportGets = 0;

  /// How many of [viewportGets] have been answered, so a test can tell the pane has no read in flight.
  int viewportAnswered = 0;

  /// When set, a viewport read answers from the objects as they were when it
  /// arrived but only after this completes, like a slow response in flight.
  Completer<void>? viewportGate;

  /// The head `GET .../canvas/ops` reports; null echoes the caller's cursor.
  int? opsHead;

  /// Whether `GET .../canvas/ops` reports that the client must hard-reset.
  bool opsReset = false;

  /// Every `GET .../canvas/ops` the pane sent: every viewport fetch runs a
  /// catch-up afterward, so this file's own tests only need the default
  /// answer below to keep paging correct - it is not itself under test here.
  int opsGets = 0;

  /// Every `POST .../canvas/ops` (remove, clear, restore) the pane sent.
  final List<Map<String, dynamic>> postedOps = [];

  /// Every op POST, refused ones included.
  final List<Map<String, dynamic>> attemptedOps = [];

  /// When set, an accepted op answers only once this completes.
  Completer<void>? opsGate;

  /// Every placement POST, refused ones included.
  int placeAttempts = 0;

  /// Every `DELETE .../canvas/objects/{id}` (a Delete, always for good) the pane sent.
  final List<String> deletedObjects = [];

  /// The status a Delete is answered with; anything but 200 refuses it.
  int deleteStatus = 200;
  var _opSeq = 0;

  /// The caller's own timeout, Unix milliseconds, served on `/me`.
  int? timedOutUntil;

  /// The server version served on `/version`.
  String serverVersion = '0.102.0';

  /// Answers a request before every route below when it returns a response, for a suite with routes of its own.
  FutureOr<http.Response?> Function(http.Request request)? routes;

  /// A caller that also needs `voiceControllerProvider` or `blocksProvider`
  /// stubbed (the presence-layer suite) appends onto this rather than this
  /// fixture growing a case for every consumer's own needs.
  ProviderContainer container({
    List<Override> extraOverrides = const [],
  }) => ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: testTokens)),
      // The real one asks a plugin for its folder, which can fail after the test is over.
      databaseProvider.overrideWith((ref) async => throw StateError('n/a')),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      liveEventsProvider.overrideWithValue(events.stream),
      mockApiOverride((request) async {
        if (await routes?.call(request) case final answered?) return answered;
        if (request.url.path.endsWith('/me')) {
          return jsonResponse({
            'id': 'me',
            'username': 'me',
            'display_name': 'Me',
            'created_at': 0,
            'permissions': mePermissions,
            if (timedOutUntil != null) 'timed_out_until': timedOutUntil,
          });
        }
        if (request.url.path.endsWith('/permissions')) {
          return jsonResponse({'permissions': channelPermissions});
        }
        if (request.url.path == '/version') {
          return jsonResponse({
            'name': 'slim-m',
            'version': serverVersion,
            'protocol': 1,
            'push_enabled': false,
            'invite_required': false,
            'claimed': true,
            'canvas_note_style': true,
          });
        }
        if (request.method == 'DELETE' &&
            request.url.path.contains('/canvas/objects/')) {
          if (deleteStatus != 200) {
            return http.Response(
              jsonEncode({'error': 'no'}),
              deleteStatus,
              headers: {'content-type': 'application/json'},
            );
          }
          final id = request.url.pathSegments.last;
          deletedObjects.add(id);
          return jsonResponse(
            objects.firstWhere(
              (o) => o['id'] == id,
              orElse: () => canvasObjectJson(id),
            ),
          );
        }
        if (request.url.path.endsWith('/canvas/ops') &&
            request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          attemptedOps.add(body);
          if (opsPostStatus != 201) {
            return http.Response(
              jsonEncode({'error': 'no'}),
              opsPostStatus,
              headers: {'content-type': 'application/json'},
            );
          }
          await opsGate?.future;
          postedOps.add(body);
          if (body['kind'] == 'move') {
            for (final o in objects.where(
              (o) => o['id'] == body['object_id'],
            )) {
              o
                ..['x'] = body['x']
                ..['y'] = body['y']
                ..['w'] = body['w']
                ..['h'] = body['h'];
            }
          }
          _opSeq++;
          final seq = max(_opSeq, objects.length + postedOps.length);
          if (body['kind'] == 'clear') {
            // The server echoes a clear to everyone, its author included.
            scheduleMicrotask(
              () => events.add(
                api.CanvasCleared(
                  channelId: 'c1',
                  seq: seq,
                  opId: 'server-op-$_opSeq',
                  beforeSeq: body['before_seq'] as int,
                ),
              ),
            );
          }
          return http.Response(
            jsonEncode({
              'op': {
                'id': 'server-op-$_opSeq',
                'seq': seq,
                'kind': body['kind'],
                // A remove takes every id it names, as the server does for live unlocked ones.
                'affected': (body['object_ids'] as List?)?.length ?? 1,
                'created_at': 0,
              },
              'fresh': true,
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path.endsWith('/canvas/ops')) {
          opsGets++;
          // Echoes the cursor back as the latest seq, so this fixture never answers `reset` or reports a gap.
          final afterSeq = int.parse(request.url.queryParameters['after_seq']!);
          return jsonResponse({
            'ops': <Object>[],
            'latest_seq': opsHead ?? afterSeq,
            'has_more': false,
            'reset': opsReset,
          });
        }
        if (request.url.path.endsWith('/canvas/media-slots')) {
          return jsonResponse({'slots': <Object>[]});
        }
        if (request.url.path.endsWith('/canvas/object-locks')) {
          return jsonResponse({'object_ids': <Object>[]});
        }
        if (request.url.path.contains('/canvas/media-slots/')) {
          final segments = request.url.pathSegments;
          return jsonResponse({
            'kind': segments[segments.length - 2],
            'user_id': segments.last,
            'x': 0.0,
            'y': 0.0,
            'w': 1.0,
            'h': 1.0,
            'locked': false,
            'sent_to_back': false,
            'updated_at': 0,
          });
        }
        if (request.url.path == '/attachments' && request.method == 'POST') {
          attachmentUploads++;
          attachmentUploadChannels.add(
            request.url.queryParameters['channel_id'],
          );
          if (attachmentUploadStatus != 200) {
            return http.Response(
              jsonEncode({'error': 'refused'}),
              attachmentUploadStatus,
              headers: {'content-type': 'application/json'},
            );
          }
          return jsonResponse({
            'id': 'sha-pasted',
            'filename': 'pasted-image.png',
            'content_type': 'image/png',
            'size': canvasPngFixture.length,
          });
        }
        if (request.url.path.startsWith('/attachments/')) {
          attachmentFetches++;
          if (attachmentFetchStatus != 200) {
            return http.Response(
              jsonEncode({'error': 'no'}),
              attachmentFetchStatus,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response.bytes(
            canvasPngFixture,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (!request.url.path.endsWith('/canvas/objects')) {
          return jsonResponse(<Object>[]);
        }
        if (request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          placeAttempts++;
          if (placeDelay > Duration.zero) {
            await Future<void>.delayed(placeDelay);
          }
          if (placeStatus != 201) {
            await refuseGate?.future;
            return http.Response(
              jsonEncode({'error': 'no'}),
              placeStatus,
              headers: {'content-type': 'application/json'},
            );
          }
          posted.add(body);
          await placeGate?.future;
          return http.Response(
            jsonEncode({
              ...canvasObjectJson(
                body['id'] as String,
                seq: 100 + posted.length,
              ),
              'kind': body['kind'],
              'x': body['x'],
              'y': body['y'],
              'w': body['w'],
              'h': body['h'],
              'props': body['props'],
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
        }
        viewportGets++;
        final snapshot = List<Map<String, dynamic>>.of(objects);
        final head = max(snapshot.length, _eventHead);
        final gate = viewportGate;
        if (gate != null) await gate.future;
        viewportAnswered++;
        if (viewportStatus != 200) {
          return http.Response(
            jsonEncode({'error': 'no', 'code': ?viewportCode}),
            viewportStatus,
            headers: {'content-type': 'application/json'},
          );
        }
        return jsonResponse({
          'objects': snapshot,
          'has_more': hasMore,
          'latest_seq': head,
        });
      }),
      ...extraOverrides,
    ],
  );
}

/// Pumps the pane. Most suites were written against a free camera at the
/// origin with the pen armed, so [board] false lifts the shared-board frame and
/// [tool] arms that tool by its label; the board and open-on-pan suites ask for
/// the real defaults with `board: true, tool: null`.
Future<void> pumpCanvasPane(
  WidgetTester tester,
  ProviderContainer container, {
  bool board = false,
  String? tool = 'Pen',
  Widget? below,
}) async {
  const pane = CanvasPane(channelId: 'c1');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: below == null
              ? pane
              : Column(
                  children: [
                    const Expanded(child: pane),
                    below,
                  ],
                ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  if (!board) {
    surfaceDocument(tester)
      ..setBoard(null)
      ..setCamera(const Camera());
  }
  final button = find.bySemanticsLabel(tool ?? '');
  if (tool != null && button.evaluate().isNotEmpty) {
    await tester.tap(button, warnIfMissed: false);
    await tester.pump();
  }
}

CanvasDocument surfaceDocument(WidgetTester tester) {
  final surface = tester.widget<CanvasSurface>(find.byType(CanvasSurface));
  return surface.document;
}

/// The screen point for a [world] coordinate, given the surface's default
/// camera (`Camera(x: 0, y: 0, zoom: 1)`, which nothing in either suite
/// moves): world and local surface coordinates coincide, so this only has
/// to add the surface's own on-screen origin.
Offset screenFor(WidgetTester tester, Offset world) =>
    tester.getTopLeft(find.byType(CanvasSurface)) + world;
