// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The inbox preview drops a re-post of a blocked member even when its extras were never held.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';
import 'package:slimm_app/src/features/messages/providers/inbox.dart';
import 'package:slimm_app/src/features/messages/providers/repost_checker.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/fake_blocks.dart';

Future<(ProviderContainer, List<String>)> _setup(int channels) async {
  SharedPreferences.setMockInitialValues({});
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await store.upsertChannels([
    for (var i = 0; i < channels; i++)
      api.Channel(id: 'c$i', name: 'c$i', kind: 'text', createdAt: 1),
  ]);
  for (var i = 0; i < channels; i++) {
    await store.applyMessage(
      api.Message(
        id: 'm$i',
        channelId: 'c$i',
        authorId: 'bot',
        authorDisplayName: 'starboard',
        seq: 1,
        content: 'bob said this',
        createdAt: 1000 + i,
        editedAt: null,
        mentionsMe: false,
      ),
    );
  }
  final requests = <String>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'self',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 4102444800000,
          ),
        ),
      ),
      storeProvider.overrideWith((ref) async => store),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      preferencesProvider.overrideWith(
        (ref) => SharedPreferences.getInstance(),
      ),
      blocksProvider.overrideWith(
        (ref) => FixedBlocksController(ref, const BlocksState(ids: {'bob'})),
      ),
      mockApiOverride((request) async {
        final match = RegExp(
          r'^/channels/(c\d+)/messages/(m\d+)$',
        ).firstMatch(request.url.path);
        if (match == null) return http.Response('{}', 404);
        requests.add(match.group(2)!);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return http.Response(
          jsonEncode({
            'id': match.group(2),
            'channel_id': match.group(1),
            'author_id': 'bot',
            'seq': 1,
            'content': 'bob said this',
            'created_at': 1000,
            'repost_of_author_id': 'bob',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  return (container, requests);
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test('a re-post of a blocked member is no preview after a restart', () async {
    final (container, _) = await _setup(1);
    container.listen(inboxRepostCheckProvider, (_, _) {});
    final previews = <String?>[];
    container.listen(inboxProvider, (_, next) {
      final entries = next.valueOrNull;
      if (entries != null && entries.isNotEmpty) {
        previews.add(entries.single.message?.id);
      }
    });

    await _until(() => previews.contains(null));

    expect(previews.first, 'm0');
    expect(previews.last, isNull);
    expect(container.read(messageExtrasProvider), contains('m0'));
  });

  test(
    'one request per preview, held through a retain, never from the home card',
    () async {
      const n = 10;
      final (container, requests) = await _setup(n);
      container.listen(inboxProvider, (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(requests, isEmpty);

      container.listen(inboxRepostCheckProvider, (_, _) {});
      await _until(() => requests.length >= n);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(requests.length, n);

      container
          .read(messageExtrasProvider.notifier)
          .retain({}, openChannelIds: {});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(container.read(messageExtrasProvider).keys, hasLength(n));
      expect(requests.length, n);
      final entries = container.read(inboxProvider).valueOrNull!;
      expect(entries.every((e) => e.message == null), isTrue);
    },
  );
}
