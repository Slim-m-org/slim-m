// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The watch session read and its tick frame. See
/// docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

SlimmApi _client(http.Response Function(http.Request) answer) =>
    testApi((request) async => answer(request),
        session: SessionStore(
          tokens: const TokenPair(
            userId: 'u1',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 4102444800000,
          ),
        ));

const _session = {
  'channel_id': 'c1',
  'bot_user_id': 'b1',
  'item_id': 'item-1',
  'title': 'A Film',
  'duration_ms': 5400000,
  'playing': true,
  'position_ms': 5025000,
  'sampled_at_ms': 1000,
  'epoch': 2,
  'controller_user_id': null,
  'ttl_ms': 30000,
  'server_time_ms': 3500,
};

void main() {
  test('reads the session the route returns', () async {
    late http.Request seen;
    final client = _client((request) {
      seen = request;
      return http.Response(
        jsonEncode(_session),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final session = await client.getWatchSession('c1');
    expect(seen.method, 'GET');
    expect(seen.url.path, '/channels/c1/watch-session');
    expect(session!.title, 'A Film');
    expect(session.positionMs, 5025000);
    expect(session.serverTimeMs - session.sampledAtMs, 2500);
    expect(session.controllerUserId, isNull);
    expect(session.ttlMs, 30000);
  });

  test('reads the provider, and a server without one as jellyfin', () async {
    Future<WatchSession> read(Map<String, Object?> body) async =>
        (await _client(
          (request) => http.Response(
            jsonEncode(body),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ).getWatchSession('c1'))!;
    expect((await read(_session)).provider, WatchProvider.jellyfin);
    expect(
      (await read({..._session, 'provider': 'youtube'})).provider,
      WatchProvider.youtube,
    );
    expect(
      (await read({..._session, 'provider': 'vimeo'})).provider,
      WatchProvider.other,
    );
  });

  test('reads what the bot offers for direct play and who is direct', () async {
    final client = _client(
      (request) => http.Response(
        jsonEncode({
          ..._session,
          'direct_play': {
            'base_url': 'http://10.0.0.5:8096',
            'verified_user_ids': ['u1'],
            'unverified_user_ids': ['u2'],
          },
          'direct_viewer_ids': ['u1'],
        }),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    final session = (await client.getWatchSession('c1'))!;
    expect(session.directPlay!.baseUrl, 'http://10.0.0.5:8096');
    expect(session.directPlay!.verifiedUserIds, ['u1']);
    expect(session.directPlay!.unverifiedUserIds, ['u2']);
    expect(session.directViewerIds, ['u1']);
  });

  test('a session without an offer reads as none', () async {
    final client = _client(
      (request) => http.Response(
        jsonEncode(_session),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    final session = (await client.getWatchSession('c1'))!;
    expect(session.directPlay, isNull);
    expect(session.directViewerIds, isEmpty);
  });

  test('reports playing directly with the documented body', () async {
    late http.Request seen;
    final client = _client((request) {
      seen = request;
      return http.Response('', 204);
    });
    await client.reportWatchViewing('c1', direct: true);
    expect(seen.method, 'PUT');
    expect(seen.url.path, '/channels/c1/watch-session/viewing');
    expect(jsonDecode(seen.body), {'direct': true});
  });

  test('a room with nothing playing is null, not an error', () async {
    final client = _client(
      (_) => http.Response(
        jsonEncode({'error': 'no watch session'}),
        404,
        headers: {'content-type': 'application/json'},
      ),
    );
    expect(await client.getWatchSession('c1'), isNull);
  });

  test('parses a watch.tick frame and drops a malformed one', () {
    final tick = ServerEvent.parse(
      jsonEncode({
        'type': 'watch.tick',
        'channel_id': 'c1',
        'bot_user_id': 'b1',
        'ended': true,
        'item_id': 'item-1',
        'playing': false,
        'position_ms': 7000,
        'sampled_at_ms': 1,
        'epoch': 3,
      }),
    );
    expect(tick, isA<WatchTick>());
    tick as WatchTick;
    expect(tick.positionMs, 7000);
    expect(tick.playing, isFalse);
    expect(tick.epoch, 3);
    expect(tick.botUserId, 'b1');
    expect(tick.ended, isTrue);
    expect(tick.revision, isNull, reason: 'an older server sends none');

    final bad = ServerEvent.parse(
      jsonEncode({'type': 'watch.tick', 'channel_id': 'c1'}),
    );
    expect(bad, isNot(isA<WatchTick>()));
  });

  test('reads the player and the revision, and a tick carries its revision',
      () {
    final client = _client(
      (request) => http.Response(
        jsonEncode({
          ..._session,
          'revision': 4,
          'player': {
            'seek_control_id': 'jf-seek',
            'hidden_control_ids': ['jf-back'],
            'choices': [
              {
                'control_id': 'jf-captions',
                'selected_id': 's2',
                'options': [
                  {'id': 'off', 'label': 'Off'},
                  {'id': 's2', 'label': 'English'},
                ],
              },
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    return client.getWatchSession('c1').then((session) {
      expect(session!.revision, 4);
      final player = session.player!;
      expect(player.seekControlId, 'jf-seek');
      expect(player.hiddenControlIds, ['jf-back']);
      expect(player.choices.single.controlId, 'jf-captions');
      expect(player.choices.single.selectedId, 's2');
      expect(player.choices.single.options.last.label, 'English');
    });
  });

  test('a session without a player or revision reads as none', () async {
    final client = _client(
      (request) => http.Response(
        jsonEncode(_session),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    final session = (await client.getWatchSession('c1'))!;
    expect(session.player, isNull);
    expect(session.revision, isNull);
  });

  test('a watch.tick frame carries its revision', () {
    final tick = ServerEvent.parse(
      jsonEncode({
        'type': 'watch.tick',
        'channel_id': 'c1',
        'bot_user_id': 'b1',
        'ended': false,
        'item_id': 'item-1',
        'playing': true,
        'position_ms': 1,
        'sampled_at_ms': 1,
        'epoch': 3,
        'revision': 5,
      }),
    );
    expect((tick as WatchTick).revision, 5);
  });
}
