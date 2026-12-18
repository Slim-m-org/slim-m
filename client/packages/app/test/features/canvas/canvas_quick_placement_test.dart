// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// [CanvasQuickPlacement.placeNote]: the request it actually posts carries
/// [noteBoxFor]'s own box, not the old fixed default - the integration
/// point `canvas_note_sizing_test.dart` cannot see on its own.
library;

import 'dart:convert';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/widgets/canvas_note_sizing.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_quick_placement.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

void main() {
  testWidgets(
    "a placed note's request carries noteBoxFor's own size, not a fixed one",
    (tester) async {
      final requests = <Map<String, dynamic>>[];
      final client = testApi(
        (request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          requests.add(body);
          return http.Response(
            jsonEncode({
              'id': body['id'],
              'kind': 'note',
              'z_index': 1,
              'x': body['x'],
              'y': body['y'],
              'w': body['w'],
              'h': body['h'],
              'props': body['props'],
              'author_id': 'me',
              'seq': 1,
              'created_at': 0,
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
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
      final placement = CanvasQuickPlacement(
        client: client,
        channelId: 'c1',
        document: CanvasDocument(),
        timedOutUntil: () => null,
      );
      final longText = List.filled(40, 'a whole sentence.').join(' ');

      await placement.placeNote(
        Offset.zero,
        longText,
        onError: (_) => fail('must not error'),
      );

      final expected = noteBoxFor(
        longText,
        width: defaultNoteWidth * defaultBoxScale(1),
        minHeight: defaultNoteHeight * defaultBoxScale(1),
        fontSize: noteFontSizeForWidth(defaultNoteWidth * defaultBoxScale(1)),
      );
      expect(requests.single['w'], expected.width);
      expect(requests.single['h'], expected.height);
      expect(requests.single['props'], isNot(contains('font_size')));
      expect(
        requests.single['h'],
        greaterThan(defaultNoteHeight * defaultBoxScale(1)),
        reason: 'the whole point: a long note gets more than the default',
      );
    },
  );

  testWidgets('a dragged note takes the box that was dragged', (tester) async {
    final requests = <Map<String, dynamic>>[];
    final client = testApi(
      (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        requests.add(body);
        return http.Response(
          jsonEncode({
            'id': body['id'],
            'kind': 'note',
            'z_index': 1,
            'x': body['x'],
            'y': body['y'],
            'w': body['w'],
            'h': body['h'],
            'props': body['props'],
            'author_id': 'me',
            'seq': 1,
            'created_at': 0,
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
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
    final placement = CanvasQuickPlacement(
      client: client,
      channelId: 'c1',
      document: CanvasDocument(),
      timedOutUntil: () => null,
    );

    await placement.placeNote(
      const Offset(500, 400),
      'hi',
      draggedSize: const Size(660, 420),
      onError: (_) => fail('must not error'),
    );

    final body = requests.single;
    expect(body['x'], 170);
    expect(body['y'], 190);
    expect(body['w'], 660);
    expect(body['h'], 420);
    expect(body['props'], isNot(contains('font_size')));
  });

  testWidgets(
    'a timed-out caller hears the freeze named, not a generic refusal',
    (tester) async {
      final client = testApi(
        (request) async => http.Response('{"error":"no"}', 403),
        session: api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'me',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      );
      // A little past the exact hour so a later real-clock read cannot truncate this down a bucket.
      final until = DateTime.now()
          .add(const Duration(hours: 2, minutes: 5))
          .millisecondsSinceEpoch;
      final placement = CanvasQuickPlacement(
        client: client,
        channelId: 'c1',
        document: CanvasDocument(),
        timedOutUntil: () => until,
      );

      String? error;
      await placement.placeShape(
        Offset.zero,
        CanvasShapeKind.rectangle,
        onError: (message) => error = message,
      );

      expect(error, contains("You're timed out"));
      expect(error, contains('2h'));
    },
  );

  testWidgets(
    'a shape a clear swept while its reply was in flight is not kept',
    (tester) async {
      final client = testApi(
        (request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'id': body['id'],
              'kind': 'shape',
              'z_index': 1,
              'x': body['x'],
              'y': body['y'],
              'w': body['w'],
              'h': body['h'],
              'props': body['props'],
              'author_id': 'me',
              'seq': 5,
              'created_at': 0,
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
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
      final document = CanvasDocument();
      final placement = CanvasQuickPlacement(
        client: client,
        channelId: 'c1',
        document: document,
        timedOutUntil: () => null,
        clearedSincePlacement: (_) => true,
      );

      final placed = await placement.placeShape(
        Offset.zero,
        CanvasShapeKind.rectangle,
        onError: (_) => fail('must not error'),
      );

      expect(placed, isNotNull);
      expect(document.isAlive(placed!.id), isFalse);
      expect(document.wasRemoved(placed.id), isTrue);
    },
  );

  testWidgets('a flipped arrow is placed with the way it points', (
    tester,
  ) async {
    final requests = <Map<String, dynamic>>[];
    final client = testApi(
      (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        requests.add(body);
        return http.Response(
          jsonEncode({
            'id': body['id'],
            'kind': 'shape',
            'z_index': 1,
            'x': body['x'],
            'y': body['y'],
            'w': body['w'],
            'h': body['h'],
            'props': body['props'],
            'author_id': 'me',
            'seq': 1,
            'created_at': 0,
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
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
    final placement = CanvasQuickPlacement(
      client: client,
      channelId: 'c1',
      document: CanvasDocument(),
      timedOutUntil: () => null,
    );

    await placement.placeShape(
      Offset.zero,
      CanvasShapeKind.arrow,
      flipX: true,
      onError: (_) => fail('must not error'),
    );
    await placement.placeShape(
      Offset.zero,
      CanvasShapeKind.arrow,
      onError: (_) => fail('must not error'),
    );

    expect(requests[0]['props'], {'shape': 'arrow', 'flip_x': true});
    expect(requests[1]['props'], {'shape': 'arrow'});
  });

  testWidgets("a tapped shape's create request carries its own w and h", (
    tester,
  ) async {
    final requests = <Map<String, dynamic>>[];
    final client = testApi(
      (request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        requests.add(body);
        return http.Response(
          jsonEncode({
            'id': body['id'],
            'kind': 'shape',
            'z_index': 1,
            'x': body['x'],
            'y': body['y'],
            'w': body['w'],
            'h': body['h'],
            'props': body['props'],
            'author_id': 'me',
            'seq': 1,
            'created_at': 0,
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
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
    final placement = CanvasQuickPlacement(
      client: client,
      channelId: 'c1',
      document: CanvasDocument(),
      timedOutUntil: () => null,
    );

    await placement.placeShape(
      Offset.zero,
      CanvasShapeKind.rectangle,
      onError: (_) => fail('must not error'),
    );

    expect(requests.single['w'], defaultShapeWidth * defaultBoxScale(1));
    expect(requests.single['h'], defaultShapeHeight * defaultBoxScale(1));
  });

  group('a tapped box is sized to the view, not to the board', () {
    Future<List<Map<String, dynamic>>> placeAt(
      double zoom,
      Future<void> Function(CanvasQuickPlacement placement) place,
    ) async {
      final requests = <Map<String, dynamic>>[];
      final client = testApi(
        (request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          requests.add(body);
          return http.Response(
            jsonEncode({
              ...body,
              'z_index': 1,
              'author_id': 'me',
              'seq': 1,
              'created_at': 0,
            }),
            201,
            headers: {'content-type': 'application/json'},
          );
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
      final document = CanvasDocument()
        ..setBoard(canvasBoard, sharedArea: canvasSharedArea)
        ..setCamera(Camera(zoom: zoom));
      await place(
        CanvasQuickPlacement(
          client: client,
          channelId: 'c1',
          document: document,
          timedOutUntil: () => null,
        ),
      );
      return requests;
    }

    Future<double> shapeWidthAt(double zoom) async {
      final sent = await placeAt(
        zoom,
        (p) => p.placeShape(
          Offset.zero,
          CanvasShapeKind.rectangle,
          onError: (_) => fail('must not error'),
        ),
      );
      return (sent.single['w'] as num).toDouble();
    }

    testWidgets('zooming in makes a new shape smaller in the world', (
      tester,
    ) async {
      final near = await shapeWidthAt(1.5);
      final mid = await shapeWidthAt(0.8);

      expect(near, lessThan(mid));
      expect(
        near * 1.5,
        closeTo(defaultShapeWidth * defaultBoxScale(1.5) * 1.5, 0.01),
      );
    });

    testWidgets('zoomed out it stops at the world default', (tester) async {
      expect(await shapeWidthAt(0.1), defaultShapeWidth);
    });

    testWidgets('zoomed far in it stops at the floor', (tester) async {
      expect(
        await shapeWidthAt(8),
        closeTo(defaultShapeWidth * minDefaultBoxScale, 0.001),
      );
    });

    testWidgets('a tapped note takes the same share of its default box', (
      tester,
    ) async {
      final sent = await placeAt(
        1.5,
        (p) => p.placeNote(
          Offset.zero,
          'hi',
          onError: (_) => fail('must not error'),
        ),
      );

      expect(
        (sent.single['w'] as num).toDouble(),
        closeTo(defaultNoteWidth * defaultBoxScale(1.5), 0.001),
      );
    });
  });
}
