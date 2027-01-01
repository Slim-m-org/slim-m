// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeping up with Discord: the routes, and what messages and channels say of it.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

Map<String, Object?> _link({String state = 'running'}) => {
      'state': state,
      'mode': 'replies',
      'bot_name': 'Lantern bot',
      'space': 'https://space.example',
      'space_confirmed': true,
      'guild_name': 'Lantern',
      'live': false,
      'catching_up': 1200,
      'reachable': true,
      'last_message_at': 77,
      'held_from_discord': 80,
      'undone_from_discord': 80,
      'channels': [
        {'channel_id': 'c1', 'mode': 'replies'},
        {'channel_id': 'c2', 'mode': 'in'},
        {'channel_id': 'c3', 'mode': 'something new'},
      ],
      'created_at': 10,
    };

Map<String, Object?> _message([Map<String, Object?> more = const {}]) => {
      'id': 'm1',
      'channel_id': 'c1',
      'author_id': 'u1',
      'author_display_name': 'Ann',
      'seq': 4,
      'content': 'hi',
      'created_at': 1,
      ...more,
    };

void main() {
  test('a message says whether it may be answered on Discord', () {
    expect(Message.fromJson(_message()).onDiscord, isFalse);
    expect(Message.fromJson(_message({'on_discord': true})).onDiscord, isTrue);
  });

  test('a sent reply says how it stands with Discord', () {
    DiscordReply? read(Object? wire) =>
        Message.fromJson(_message({'sent_to_discord': wire})).sentToDiscord;
    expect(read(null), isNull);
    expect(read('waiting'), DiscordReply.waiting);
    expect(read('sent'), DiscordReply.sent);
    expect(read('refused'), DiscordReply.refused);
    expect(read('something new'), isNull);
  });

  test('a channel says how it keeps up with Discord', () {
    DiscordLinkMode? read(Map<String, Object?> more) => Channel.fromJson({
          'id': 'c1',
          'name': 'general',
          'kind': 'text',
          'created_at': 1,
          ...more,
        }).discordSync;
    expect(read({}), isNull);
    expect(read({'discord_sync': 'replies'}), DiscordLinkMode.replies);
    expect(read({'discord_sync': 'in'}), DiscordLinkMode.fromDiscord);
  });

  group('sending', () {
    Future<Map<String, dynamic>> bodyOf({
      String? replyToId,
      required bool toDiscord,
    }) async {
      late Map<String, dynamic> body;
      final api = testApi((request) async {
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(_message()), 201);
      });
      await api.sendMessage(
        channelId: 'c1',
        id: 'm1',
        content: 'hi',
        replyToId: replyToId,
        toDiscord: toDiscord,
      );
      return body;
    }

    test('names Discord only for a reply that is to go there', () async {
      expect(
        await bodyOf(replyToId: 'm0', toDiscord: true),
        containsPair('to_discord', true),
      );
      expect(
        await bodyOf(replyToId: 'm0', toDiscord: false),
        isNot(contains('to_discord')),
      );
      expect(await bodyOf(toDiscord: true), isNot(contains('to_discord')));
    });

    test('a refusal because of Discord keeps its reason', () async {
      final api = testApi(
        (_) async => http.Response(
          jsonEncode({'error': 'no', 'code': discordAccountNeededCode}),
          422,
        ),
      );
      await expectLater(
        api.sendMessage(channelId: 'c1', id: 'm1', content: 'hi'),
        throwsA(
          isA<ApiException>().having(
            isDiscordRefusal,
            'isDiscordRefusal',
            isTrue,
          ),
        ),
      );
      expect(isDiscordRefusal(const BadRequestException('no')), isFalse);
    });
  });

  group('the link', () {
    test('a member reads only whether they can reply', () async {
      final api = testApi((request) async {
        expect((request.method, request.url.path), ('GET', '/discord-link'));
        return http.Response(jsonEncode({'can_reply': true}), 200);
      });
      final status = await api.getDiscordLink();
      expect(status.canReply, isTrue);
      expect(status.link, isNull);
    });

    test('an administrator reads how it stands', () async {
      final api = testApi(
        (_) async => http.Response(
          jsonEncode({'can_reply': false, 'link': _link()}),
          200,
        ),
      );
      final status = await api.getDiscordLink();
      final link = status.link!;
      expect(status.canReply, isFalse);
      expect(link.state, DiscordLinkState.running);
      expect((link.isLive, link.isReachable), (false, true));
      expect((link.catchingUp, link.lastMessageAt), (1200, 77));
      expect((link.heldFromDiscord, link.needsHeldChoice), (80, true));
      expect(
        [for (final channel in link.channels) channel.mode],
        [DiscordLinkMode.replies, DiscordLinkMode.fromDiscord, null],
      );
    });

    test('ending it with deletes held back asks for a choice', () async {
      final api = testApi(
        (_) async => http.Response(
          jsonEncode({'error': '20 deletes wait', 'code': 'held_deletes'}),
          409,
        ),
      );
      await expectLater(
        api.stopDiscordLink(),
        throwsA(
          isA<ConflictException>().having(
            (e) => e.needsHeldChoice,
            'needsHeldChoice',
            isTrue,
          ),
        ),
      );
    });

    test('an unknown state offers a new start', () {
      expect(
        DiscordLink.fromJson(_link(state: 'something new')).state,
        DiscordLinkState.ended,
      );
    });

    test('each act asks its own route', () async {
      final asked = <String>[];
      final api = testApi((request) async {
        asked.add(
          '${request.method} ${request.url.path}'
          '${request.url.hasQuery ? '?${request.url.query}' : ''}'
          '${request.body.isEmpty ? '' : ' ${request.body}'}',
        );
        return request.method == 'PUT'
            ? http.Response('', 204)
            : http.Response(jsonEncode(_link()), 200);
      });
      await api.beginDiscordLink('secret');
      await api.renewDiscordLinkCode();
      await api.runDiscordLink();
      await api.pauseDiscordLink();
      await api.stopDiscordLink();
      await api.stopDiscordLink(held: DiscordLinkHeld.drop);
      await api.decideDiscordLinkDeletes(
        DiscordLinkHeld.carryOut,
        fromDiscord: true,
      );
      await api.decideDiscordLinkDeletes(
        DiscordLinkHeld.drop,
        fromDiscord: false,
      );
      await api.beginDiscordLink();
      await api.setDiscordLinkChannel('c1', DiscordLinkMode.fromDiscord);
      expect(asked, [
        'POST /discord-link {"token":"secret"}',
        'POST /discord-link/code',
        'POST /discord-link/start',
        'POST /discord-link/pause',
        'DELETE /discord-link',
        'DELETE /discord-link?held=drop',
        'POST /discord-link/deletes {"from":"discord","held":"carry_out"}',
        'POST /discord-link/deletes {"from":"space","held":"drop"}',
        'POST /discord-link {}',
        'PUT /discord-link/channels/c1 {"mode":"in"}',
      ]);
    });
  });
}
