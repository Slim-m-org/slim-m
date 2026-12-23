// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A paste or an error report that outlives its pane must leave the disposed
/// document and engine alone.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/screens/canvas_image_paste.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_pane_harness.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _channel = MethodChannel('top.npcserver.slimm/clipboard_image');

void _mockClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
        switch (call.method) {
          case 'hasImage':
            return true;
          case 'readImage':
            return canvasPngFixture;
          default:
            return null;
        }
      });
}

api.SlimmApi _client(
  Completer<http.Response> place,
  Completer<void> placeStarted,
) => testApi((request) async {
  if (request.url.path == '/attachments' && request.method == 'POST') {
    return jsonResponse({
      'id': 'sha-pasted',
      'filename': 'pasted-image.png',
      'content_type': 'image/png',
      'size': canvasPngFixture.length,
    });
  }
  if (request.url.path.endsWith('/canvas/objects') &&
      request.method == 'POST') {
    placeStarted.complete();
    return place.future;
  }
  return jsonResponse(<Object>[]);
}, session: api.SessionStore(tokens: testTokens));

void main() {
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  testWidgets(
    'a paste that finishes after the pane stopped must not touch the document',
    (tester) async {
      _mockClipboard();
      final document = CanvasDocument()..setViewport(const Size(400, 300));
      final log = <String>[];
      late Completer<http.Response> place;
      late Completer<void> placeStarted;
      late CanvasImagePaste paste;
      void build() {
        place = Completer<http.Response>();
        placeStarted = Completer<void>();
        paste = CanvasImagePaste(
          client: _client(place, placeStarted),
          channelId: 'c1',
          document: document,
          onPlaced: (id) => log.add('placed $id'),
          onError: (m) => log.add('error $m'),
          timedOutUntil: () => null,
          mayPlace: () => true,
        );
      }

      await tester.runAsync(() async {
        build();
        final done = paste.pasteFromKeystroke().catchError((Object e) {
          log.add('threw ${e.runtimeType}: $e'.split('\n').first);
        });
        await placeStarted.future;
        paste.stop();
        document.dispose();
        place.complete(
          http.Response(
            jsonEncode({
              ...canvasObjectJson('p1'),
              'kind': 'image',
              'props': {
                'attachment': 'sha-pasted',
                'content_type': 'image/png',
                'width': 1,
                'height': 1,
              },
            }),
            201,
            headers: {'content-type': 'application/json'},
          ),
        );
        await done;
        await pumpEventQueue();
      });
      expect(log.where((l) => l != 'error null'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final before in [true, false]) {
    final when = before ? 'before' : 'while';
    testWidgets('a paste and what was picked $when it uploaded', (
      tester,
    ) async {
      _mockClipboard();
      final document = CanvasDocument()..setViewport(const Size(400, 300));
      if (before) document.selectedObjectId.value = 'picked';
      addTearDown(document.dispose);
      await tester.runAsync(() async {
        final paste = CanvasImagePaste(
          client: testApi((request) async {
            if (request.url.path == '/attachments') {
              if (!before) document.selectedObjectId.value = 'picked';
              return jsonResponse({
                'id': 'sha-pasted',
                'filename': 'pasted-image.png',
                'content_type': 'image/png',
                'size': canvasPngFixture.length,
              });
            }
            return http.Response(
              jsonEncode({
                ...canvasObjectJson(
                  (jsonDecode(request.body) as Map)['id'] as String,
                ),
                'kind': 'image',
                'props': {
                  'attachment': 'sha-pasted',
                  'content_type': 'image/png',
                  'width': 1,
                  'height': 1,
                },
              }),
              201,
              headers: {'content-type': 'application/json'},
            );
          }, session: api.SessionStore(tokens: testTokens)),
          channelId: 'c1',
          document: document,
          onPlaced: document.picks.take,
          onError: (_) {},
          timedOutUntil: () => null,
          mayPlace: () => true,
        );
        await paste.pasteFromKeystroke();
        await pumpEventQueue();
      });
      expect(document.objectCount.value, 1);
      final selected = document.selectedObjectId.value;
      expect(selected, before ? isNot('picked') : 'picked');
      expect(selected, isNotNull);
    });
  }

  test('reportError after the engine is disposed is a no-op', () async {
    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    final sub = container.listen(canvasEngineProvider('c1'), (_, _) {});
    final engine = container.read(canvasEngineProvider('c1').notifier);
    await container.pump();
    sub.close();
    await container.pump();
    expect(engine.mounted, isFalse);

    expect(
      () => engine.reportError('That image could not be pasted.'),
      returnsNormally,
    );
  });
}
