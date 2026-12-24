// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An emoji someone else adds shows without a restart: the frame re-reads the set.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/emoji_news.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';

ProviderContainer _container(
  Stream<api.ServerEvent> events,
  http.Client client,
) => ProviderContainer(
  overrides: [
    liveEventsProvider.overrideWithValue(events),
    apiProvider.overrideWithValue(
      api.SlimmApi(
        baseUrl: Uri.parse('http://localhost'),
        session: api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'u',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
        httpClient: client,
      ),
    ),
  ],
);

void main() {
  test('emoji.changed reads the emoji again', () async {
    final saved = emojiNewsSpread;
    emojiNewsSpread = Duration.zero;
    addTearDown(() => emojiNewsSpread = saved);
    var names = ['blob'];
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final client = MockClient(
      (_) async => http.Response(
        '[${names.map((n) => '{"id":"$n","name":"$n","created_at":1}').join(',')}]',
        200,
      ),
    );
    final container = _container(events.stream, client);
    addTearDown(container.dispose);
    container.listen(customEmojiProvider, (_, _) {});
    Future<List<String>> shown() async => [
      for (final one in await container.read(customEmojiProvider.future))
        one.name,
    ];

    expect(await shown(), ['blob']);
    names = ['blob', 'drop'];
    events.add(const api.EmojiChanged());
    await pumpEventQueue();
    expect(await shown(), ['blob', 'drop']);
  });

  test('a run of changes is read once, and once more after a read', () async {
    final saved = emojiNewsSpread;
    emojiNewsSpread = Duration.zero;
    addTearDown(() => emojiNewsSpread = saved);
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final held = <Completer<http.Response>>[];
    final container = _container(
      events.stream,
      MockClient((_) {
        held.add(Completer());
        return held.last.future;
      }),
    );
    addTearDown(container.dispose);
    container.listen(customEmojiProvider, (_, _) {});
    await pumpEventQueue();

    for (var i = 0; i < 20; i++) {
      events.add(const api.EmojiChanged());
      await pumpEventQueue();
    }
    expect(held, hasLength(1), reason: 'none beside the read in flight');

    held.first.complete(http.Response('[]', 200));
    await pumpEventQueue();
    expect(held, hasLength(2));
    held.last.complete(http.Response('[]', 200));
    await pumpEventQueue();
    expect(held, hasLength(2));
  });
}
