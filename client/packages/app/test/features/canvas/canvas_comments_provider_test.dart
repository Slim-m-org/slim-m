// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The badge counts and the open thread: read once, kept current by frames, never double counted.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/providers/canvas_comments.dart';
import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';

const _board = 'board';
const _json = {'content-type': 'application/json'};

Map<String, dynamic> _comment(
  String id, {
  String author = 'ada',
  List<String> mentions = const [],
}) => {
  'id': id,
  'channel_id': _board,
  'object_id': 'o1',
  'author_id': author,
  'body': 'body $id',
  'created_at': 1,
  'edited_at': null,
  'mentions': mentions,
};

api.CanvasCommentChanged _created(
  String id, {
  int version = 0,
  String author = 'ada',
  List<String> mentions = const [],
  String object = 'o1',
}) => api.CanvasCommentChanged(
  channelId: _board,
  objectId: object,
  action: api.CanvasCommentAction.created,
  comment: api.CanvasComment.fromJson({
    ..._comment(id, author: author, mentions: mentions),
    'object_id': object,
  }),
  version: version,
);

class _World {
  _World({bool capability = true, Future<void> Function()? gate}) {
    container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(
          api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'me',
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 4102444800000,
            ),
          ),
        ),
        liveEventsProvider.overrideWithValue(frames.stream),
        syncControllerProvider.overrideWith(
          (ref) => StubSyncController(ref, SyncStatus.live),
        ),
        meProvider.overrideWith(
          (ref) async => const api.Me(
            id: 'me',
            username: 'me',
            displayName: 'Me',
            createdAt: 0,
            permissions: 0,
          ),
        ),
        serverInfoProvider.overrideWith(
          (ref) async => api.Version.fromJson({
            'name': 'slim-m',
            'version': '0.141.0',
            'protocol': 1,
            'capabilities': [if (capability) 'canvas_comments'],
          }),
        ),
        mockApiOverride((request) async {
          requests.add('${request.method} ${request.url.path}');
          if (request.url.path.endsWith('/blocks')) {
            return http.Response(jsonEncode(blocked), 200, headers: _json);
          }
          if (request.url.path.endsWith('/comment-counts')) {
            await gate?.call();
            return http.Response(
              jsonEncode({'objects': counts, 'version': countsVersion}),
              200,
              headers: _json,
            );
          }
          if (request.method == 'POST') {
            final sent = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(sent);
            return http.Response(
              jsonEncode({
                ..._comment(sent['id'] as String, author: 'me'),
                'body': sent['body'],
              }),
              201,
              headers: _json,
            );
          }
          return http.Response(
            jsonEncode({
              'comments': thread,
              'resolved': false,
              'version': threadVersion,
            }),
            200,
            headers: _json,
          );
        }),
      ],
    );
    container.listen(serverInfoProvider, (_, _) {});
    container.listen(meProvider, (_, _) {});
  }

  late final ProviderContainer container;
  final frames = StreamController<api.ServerEvent>.broadcast();
  final requests = <String>[];
  final posted = <Map<String, dynamic>>[];
  List<String> blocked = const [];
  List<Map<String, dynamic>> counts = [
    {'object_id': 'o1', 'count': 2, 'resolved': false},
  ];
  int countsVersion = 10;
  List<Map<String, dynamic>> thread = [_comment('k1'), _comment('k2')];
  int threadVersion = 10;

  CanvasCommentCountsState get state =>
      container.read(canvasCommentCountsProvider(_board));

  Future<void> dispose() async {
    container.dispose();
    await frames.close();
  }
}

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('the condition never held');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late _World world;

  Future<_World> started({
    bool capability = true,
    Future<void> Function()? gate,
  }) async {
    world = _World(capability: capability, gate: gate);
    await world.container.read(meProvider.future);
    await world.container.read(serverInfoProvider.future);
    world.container.listen(canvasCommentCountsProvider(_board), (_, _) {});
    if (capability && gate == null) await _until(() => world.state.isNotEmpty);
    return world;
  }

  tearDown(() => world.dispose());

  test("a blocked person's comment is never added to the badge", () async {
    world = _World()..blocked = ['eve'];
    await world.container.read(meProvider.future);
    await world.container.read(serverInfoProvider.future);
    world.container.listen(canvasCommentCountsProvider(_board), (_, _) {});
    int reads() =>
        world.requests.where((r) => r.endsWith('/comment-counts')).length;
    await _until(
      () =>
          world.container.read(blocksProvider).settled &&
          world.state.isNotEmpty,
    );
    final before = reads();

    world.frames.add(_created('k3', version: 11, author: 'eve'));
    await _until(() => reads() > before);
    expect(world.state['o1']!.count, 2);
  });

  test('reads the counts, and a frame newer than the read adds one', () async {
    await started();
    expect(world.state['o1']!.count, 2);

    world.frames.add(_created('k3', version: 11));
    await _until(() => world.state['o1']!.count == 3);
  });

  test('a frame the read already holds is not counted twice', () async {
    await started();

    world.frames.add(_created('k2', version: 10));
    world.frames.add(_created('k3', version: 11));
    await _until(() => world.state['o1']!.count == 3);
    expect(world.state['o1']!.count, 3);
  });

  test('a frame that lands while the read is in flight survives it', () async {
    final gate = Completer<void>();
    await started(gate: () => gate.future);
    await _until(() => world.requests.isNotEmpty);

    world.frames.add(_created('k3', version: 11));
    world.frames.add(_created('x1', version: 12, object: 'o2'));
    await _until(() => world.state.containsKey('o2'));
    gate.complete();
    await _until(() => world.state['o1']?.count == 3);
    expect(world.state['o2']!.count, 1);
  });

  test(
    'a mention of this viewer marks the badge until the thread is opened',
    () async {
      await started();

      world.frames.add(_created('k3', version: 11, mentions: ['me']));
      await _until(() => world.state['o1']!.mentionsMe);
      world.frames.add(
        _created('k4', version: 12, author: 'me', mentions: ['me']),
      );
      await _until(() => world.state['o1']!.count == 4);

      world.container
          .read(canvasCommentCountsProvider(_board).notifier)
          .markSeen('o1');
      expect(world.state['o1']!.mentionsMe, isFalse);
    },
  );

  test('your own mention of yourself never lights the badge', () async {
    await started();

    world.frames.add(
      _created('k3', version: 11, author: 'me', mentions: ['me']),
    );
    await _until(() => world.state['o1']!.count == 3);
    expect(world.state['o1']!.mentionsMe, isFalse);
  });

  test(
    'deleting the last comment clears the object, and resolving flips the flag',
    () async {
      await started();
      world.frames.add(
        const api.CanvasCommentChanged(
          channelId: _board,
          objectId: 'o1',
          action: api.CanvasCommentAction.resolved,
          version: 11,
        ),
      );
      await _until(() => world.state['o1']!.resolved);

      for (final id in ['k1', 'k2']) {
        world.frames.add(
          api.CanvasCommentChanged(
            channelId: _board,
            objectId: 'o1',
            action: api.CanvasCommentAction.deleted,
            commentId: id,
            version: 20,
          ),
        );
      }
      await _until(() => world.state.isEmpty);
    },
  );

  test('a server without comments is never asked', () async {
    await started(capability: false);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(world.requests, isEmpty);
    expect(world.state, isEmpty);
  });

  test(
    'a posted comment lands once however the frame and the answer interleave',
    () async {
      await started();
      const key = (channelId: _board, objectId: 'o1');
      world.container.listen(canvasThreadProvider(key), (_, _) {});
      await _until(
        () => world.container.read(canvasThreadProvider(key)).loaded,
      );

      final thread = world.container.read(canvasThreadProvider(key).notifier);
      world.counts = [
        {'object_id': 'o1', 'count': 3, 'resolved': false},
      ];
      world.countsVersion = 11;
      await thread.post('hello');
      final sent = world.posted.single;
      world.frames.add(
        api.CanvasCommentChanged(
          channelId: _board,
          objectId: 'o1',
          action: api.CanvasCommentAction.created,
          comment: api.CanvasComment.fromJson({
            ..._comment(sent['id'] as String, author: 'me'),
            'body': 'hello',
          }),
          version: 11,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final comments = world.container.read(canvasThreadProvider(key)).comments;
      expect(
        [for (final c in comments) c.body],
        ['body k1', 'body k2', 'hello'],
      );
      await _until(() => world.state['o1']!.count == 3);
      expect(
        world.state['o1']!.count,
        3,
        reason: 'the own frame is already in the re-read',
      );
    },
  );
}
