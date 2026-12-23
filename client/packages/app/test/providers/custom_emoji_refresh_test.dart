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
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';

void main() {
  test('emoji.changed reads the emoji again', () async {
    var names = ['blob'];
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final client = MockClient(
      (_) async => http.Response(
        '[${names.map((n) => '{"id":"$n","name":"$n","created_at":1}').join(',')}]',
        200,
      ),
    );
    final container = ProviderContainer(
      overrides: [
        liveEventsProvider.overrideWithValue(events.stream),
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
    addTearDown(container.dispose);
    container.listen(customEmojiProvider, (_, _) {});
    Future<List<String>> shown() async => [
      for (final one in await container.read(customEmojiProvider.future))
        one.name,
    ];

    expect(await shown(), ['blob']);
    names = ['blob', 'drop'];
    events.add(const api.EmojiChanged());
    await Future<void>.delayed(Duration.zero);
    expect(await shown(), ['blob', 'drop']);
  });
}
