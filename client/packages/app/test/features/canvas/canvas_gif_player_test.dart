// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A GIF stamp on the board plays: each frame is swapped in as the object's
/// bitmap, only while it is in view, allowed and marked animated.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/screens/canvas_gif_player.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_image_hydrator.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/synthetic_png.dart';

/// Two frames, 8x8, 40 ms each.
final _gif = base64Decode(
  'R0lGODlhCAAIAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQABAAAACwAAAAA'
  'CAAIAAAIDwABCBxIsKDBgwgTKkwYEAAh+QQBBAABACwAAAAACAAIAIEAAP8AAAAAAAAAAAAIDwAB'
  'CBxIsKDBgwgTKkwYEAA7',
);

class _Rig {
  _Rig({this.allowed = true, Uint8List? gif}) {
    document = CanvasDocument()..setViewport(const Size(400, 400));
    player = CanvasGifPlayer(
      document: document,
      bytesOf: (id) async {
        asked.add(id);
        return gif ?? _gif;
      },
      allowed: () => allowed,
      wait: (_) => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    hydrator = CanvasImageHydrator(
      client: testApi(
        (request) async => http.Response.bytes(
          solidPng(8, 8),
          200,
          headers: {'content-type': 'image/png'},
        ),
        session: api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'me',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      document: document,
      gifs: player,
    );
  }

  bool allowed;
  late final CanvasDocument document;
  late final CanvasGifPlayer player;
  late final CanvasImageHydrator hydrator;
  final asked = <String>[];
  var swaps = 0;

  void arrive(String id, {required bool animated, double x = 0}) {
    document
      ..applyPlaced(
        CanvasStrokeInput(
          id: id,
          seq: 1,
          zIndex: 1,
          x: x,
          y: 0,
          w: 20,
          h: 20,
          points: const [],
          width: 0,
          colorKey: '',
          kind: CanvasObjectKind.image,
          attachmentId: 'att-$id',
        ),
      )
      ..refresh();
    hydrator.hydrate(
      api.CanvasObject(
        id: id,
        kind: 'image',
        zIndex: 1,
        x: x,
        y: 0,
        w: 20,
        h: 20,
        props: {'attachment': 'att-$id', if (animated) 'animated': true},
        authorId: 'someone-else',
        seq: 1,
        createdAt: 0,
      ),
    );
  }

  void countSwaps() => document.imageFrames.addListener(() => swaps++);

  void dispose() {
    hydrator.dispose();
    document.dispose();
  }
}

void main() {
  test(
    'an animated stamp keeps swapping frames once its still is in',
    () async {
      final rig = _Rig();
      addTearDown(rig.dispose);
      rig.arrive('a', animated: true);
      await pollUntil(() => rig.document.hasImageBitmap('a'));
      rig.countSwaps();

      await pollUntil(() => rig.swaps >= 4);

      expect(rig.asked, ['att-a']);
      expect(rig.player.plays('a'), isTrue);
    },
  );

  test(
    'a stamp not marked animated is never asked for its animation',
    () async {
      final rig = _Rig();
      addTearDown(rig.dispose);
      rig.arrive('a', animated: false);
      await pollUntil(() => rig.document.hasImageBitmap('a'));
      await pumpEventQueue();

      expect(rig.asked, isEmpty);
      expect(rig.player.plays('a'), isFalse);
    },
  );

  test('reduced motion or a hold-still preference keeps the still', () async {
    final rig = _Rig(allowed: false);
    addTearDown(rig.dispose);
    rig.arrive('a', animated: true);
    await pollUntil(() => rig.document.hasImageBitmap('a'));
    await pumpEventQueue();

    expect(rig.asked, isEmpty);
  });

  test('a stamp scrolled out of view stops playing', () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    rig.arrive('a', animated: true);
    await pollUntil(() => rig.document.playingImages.contains('a'));

    rig.document
      ..setCamera(const Camera(x: 5000, y: 5000))
      ..refresh();
    rig.player.sync();

    expect(rig.player.plays('a'), isFalse);
    expect(rig.document.playingImages, isEmpty);
  });

  test('a GIF with one frame is left as a still', () async {
    final rig = _Rig(gif: solidPng(8, 8));
    addTearDown(rig.dispose);
    rig.arrive('a', animated: true);
    await pollUntil(() => rig.asked.isNotEmpty);
    await pumpEventQueue();

    expect(rig.player.plays('a'), isFalse);
  });
}
