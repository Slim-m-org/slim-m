// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reply that is also meant for Discord: the choice rides the send and every
/// retry, and a reply Discord cannot take is never sent here behind its
/// writer's back.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/discord_sync/providers/discord_reply.dart';
import 'package:slimm_app/src/features/messages/providers/failed_send_retry.dart';
import 'package:slimm_app/src/features/messages/providers/message_actions.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';

const _tokens = api.TokenPair(
  userId: 'me',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 99999999999999,
);

class _Rig {
  _Rig() {
    db = SlimmDatabase(NativeDatabase.memory());
    store = MessageStore(db);
    container = ProviderContainer(
      overrides: [
        storeProvider.overrideWith((ref) async => store),
        liveEventsProvider.overrideWithValue(
          const Stream<api.ServerEvent>.empty(),
        ),
        apiProvider.overrideWith(
          (ref) => api.SlimmApi(
            baseUrl: Uri.parse('http://localhost'),
            session: api.SessionStore(tokens: _tokens),
            httpClient: MockClient(_answer),
          ),
        ),
      ],
    );
  }

  late final SlimmDatabase db;
  late final MessageStore store;
  late final ProviderContainer container;
  final bodies = <Map<String, dynamic>>[];

  /// What the next sends are refused with; null takes them.
  http.Response? refusal;

  Future<http.Response> _answer(http.Request request) async {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    bodies.add(body);
    if (refusal case final refusal?) return refusal;
    return http.Response(
      jsonEncode({
        'id': body['id'],
        'channel_id': 'c1',
        'author_id': 'me',
        'author_display_name': 'Me',
        'seq': 1,
        'content': body['content'],
        'created_at': 0,
        'reply_to_id': body['reply_to_id'],
        if (body['to_discord'] == true) 'sent_to_discord': 'waiting',
      }),
      200,
    );
  }

  Future<void> send({bool toDiscord = true}) => sendOptimistically(
    container.read,
    id: 'm1',
    channelId: 'c1',
    authorId: 'me',
    content: 'hi',
    replyToId: 'p',
    toDiscord: toDiscord,
  );

  Future<Message> row() async => (await store.channelSnapshot('c1')).single;

  Future<void> dispose() async {
    container.dispose();
    await db.close();
  }
}

http.Response _refused(String code) =>
    http.Response(jsonEncode({'error': 'no', 'code': code}), 422);

void main() {
  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  test('a reply asks for Discord and then waits for it', () async {
    await rig.send();
    expect(rig.bodies.single['to_discord'], isTrue);
    expect((await rig.row()).sentToDiscord, api.DiscordReply.waiting);
  });

  test('a reply that stays here does not name Discord', () async {
    await rig.send(toDiscord: false);
    expect(rig.bodies.single, isNot(contains('to_discord')));
    expect((await rig.row()).sentToDiscord, isNull);
  });

  test(
    'a reply written offline goes to both once the server is back',
    () async {
      rig.refusal = http.Response('', 503);
      await rig.send();
      rig.refusal = null;
      await retryFailedSends(
        rig.container.read,
        rig.store,
        isCurrent: () => true,
      );
      expect(rig.bodies.last['to_discord'], isTrue);
      expect((await rig.row()).failed, isFalse);
    },
  );

  for (final code in [api.discordAccountNeededCode, api.notOnDiscordCode]) {
    test('$code: only its writer sends it, and then only here', () async {
      rig.refusal = _refused(code);
      await rig.send();
      final failed = await rig.row();
      expect(failed.failureReason, contains('here only'));
      expect(failed.sentToDiscord, isNull);

      rig.refusal = null;
      await retryFailedSends(
        rig.container.read,
        rig.store,
        isCurrent: () => true,
      );
      expect(rig.bodies, hasLength(1));

      await retryMessage(rig.container.read, failed);
      expect(rig.bodies.last, isNot(contains('to_discord')));
      expect((await rig.row()).failed, isFalse);
    });
  }

  test('trying Discord again asks with the same id and waits', () async {
    await rig.store.applyMessage(
      const api.Message(
        id: 'm1',
        channelId: 'c1',
        authorId: 'me',
        authorDisplayName: 'Me',
        seq: 1,
        content: 'hi',
        createdAt: 0,
        editedAt: null,
        replyToId: 'p',
        sentToDiscord: api.DiscordReply.refused,
      ),
    );
    await sendToDiscordAgain(rig.container.read, await rig.row());
    expect(rig.bodies.single, containsPair('id', 'm1'));
    expect(rig.bodies.single, containsPair('to_discord', true));
    expect((await rig.row()).sentToDiscord, api.DiscordReply.waiting);
  });
}
