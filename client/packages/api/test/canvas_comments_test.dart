// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Comment threads on canvas objects: the REST calls, the live frame and the capability.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

SlimmApi _api(MockClientHandler handler) => SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'me',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient(handler),
    );

const _json = {'content-type': 'application/json'};

const _comment = {
  'id': 'k1',
  'channel_id': 'c1',
  'object_id': 'o1',
  'author_id': 'u1',
  'body': 'look @bob',
  'created_at': 10,
  'edited_at': null,
  'mentions': ['u2'],
};

void main() {
  test('a thread reads its comments, its resolved flag and its version',
      () async {
    final api = _api((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/channels/c1/canvas/objects/o1/comments');
      return http.Response(
        jsonEncode({
          'comments': [_comment],
          'resolved': true,
          'version': 7,
        }),
        200,
        headers: _json,
      );
    });

    final thread = await api.canvasComments('c1', 'o1');

    expect(thread.resolved, isTrue);
    expect(thread.version, 7);
    expect(thread.comments.single.mentions, ['u2']);
    expect(thread.comments.single.editedAt, isNull);
  });

  test('creating sends the caller-minted id so a retry cannot double it',
      () async {
    http.Request? seen;
    final api = _api((request) async {
      seen = request;
      return http.Response(jsonEncode(_comment), 201, headers: _json);
    });

    final made = await api.createCanvasComment(
      'c1',
      'o1',
      id: 'k1',
      body: 'look @bob',
    );

    expect(seen!.method, 'POST');
    expect(jsonDecode(seen!.body), {'id': 'k1', 'body': 'look @bob'});
    expect(made.id, 'k1');
  });

  test('edit, delete, resolve and reopen use the documented verbs and paths',
      () async {
    final seen = <String>[];
    final api = _api((request) async {
      seen.add('${request.method} ${request.url.path}');
      return request.method == 'PATCH'
          ? http.Response(jsonEncode(_comment), 200, headers: _json)
          : http.Response('', 204);
    });

    await api.editCanvasComment('c1', 'o1', 'k1', body: 'x');
    await api.deleteCanvasComment('c1', 'o1', 'k1');
    await api.resolveCanvasComments('c1', 'o1');
    await api.reopenCanvasComments('c1', 'o1');

    const base = '/channels/c1/canvas/objects/o1';
    expect(seen, [
      'PATCH $base/comments/k1',
      'DELETE $base/comments/k1',
      'PUT $base/comment-resolution',
      'DELETE $base/comment-resolution',
    ]);
  });

  test('counts read each commented object and the version they were read at',
      () async {
    final api = _api((request) async {
      expect(request.url.path, '/channels/c1/canvas/comment-counts');
      return http.Response(
        jsonEncode({
          'objects': [
            {'object_id': 'o1', 'count': 3, 'resolved': false},
          ],
          'version': 4,
        }),
        200,
        headers: _json,
      );
    });

    final counts = await api.canvasCommentCounts('c1');

    expect(counts.version, 4);
    expect(counts.objects.single.count, 3);
  });

  test('canvas.comment.changed parses every action it can carry', () {
    CanvasCommentChanged parse(Map<String, Object?> extra) => ServerEvent.parse(
          jsonEncode({
            'type': 'canvas.comment.changed',
            'channel_id': 'c1',
            'object_id': 'o1',
            'version': 9,
            ...extra,
          }),
        )! as CanvasCommentChanged;

    final created = parse({
      'action': 'created',
      'comment': _comment,
      'reopened': true,
    });
    expect(created.action, CanvasCommentAction.created);
    expect(created.comment!.body, 'look @bob');
    expect(created.reopened, isTrue);
    expect(created.version, 9);

    final deleted = parse({'action': 'deleted', 'comment_id': 'k1'});
    expect((deleted.action, deleted.commentId),
        (CanvasCommentAction.deleted, 'k1'));
    expect(parse({'action': 'resolved'}).action, CanvasCommentAction.resolved);
    expect(parse({'action': 'reopened'}).action, CanvasCommentAction.reopened);
  });

  test('a frame with an unknown action is ignored rather than guessed at', () {
    final event = ServerEvent.parse(
      jsonEncode({
        'type': 'canvas.comment.changed',
        'channel_id': 'c1',
        'object_id': 'o1',
        'action': 'archived',
      }),
    );

    expect(event, isNot(isA<CanvasCommentChanged>()));
  });
}
