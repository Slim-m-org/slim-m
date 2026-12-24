// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a Space with thousands of emoji asks of the client: a search that still offers the exact
/// name, and no fetches for cells that were scrolled past while they waited their turn.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_catalog.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/fake_api.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
  'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

api.CustomEmoji _emoji(String name) =>
    api.CustomEmoji(id: name, name: name, uploaderId: 'u1', createdAt: 1);

void main() {
  test('a search puts the exact name first, then prefixes', () {
    final custom = [
      for (var i = 0; i < 20; i++) _emoji('bobcat_$i'),
      _emoji('cat_nap'),
      _emoji('cat'),
    ];

    final found = pickerResults(
      query: 'cat',
      category: EmojiCategory.custom,
      recent: const [],
      custom: custom,
    );

    expect(found.take(3).map((e) => e.token), [
      ':cat:',
      ':cat_nap:',
      ':bobcat_0:',
    ]);
  });

  test('a fetch nobody waits for any more is never sent', () async {
    final asked = <String>[];
    final gate = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(
          api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'u1',
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 9999999999999,
            ),
          ),
        ),
        mockApiOverride((request) async {
          asked.add(request.url.pathSegments[1]);
          await gate.future;
          return http.Response.bytes(_png, 200);
        }),
      ],
    );
    addTearDown(container.dispose);
    ProviderSubscription<Object?> watch(String id) =>
        container.listen(customEmojiImageProvider(id), (_, _) {});

    for (var i = 0; i < emojiImageFetchConcurrencyCap; i++) {
      watch('busy$i');
    }
    final gone = watch('scrolled_past');
    final stays = watch('on_screen');
    await pumpEventQueue();
    gone.close();
    gate.complete();
    await pumpEventQueue();

    expect(asked, contains('on_screen'));
    expect(asked, isNot(contains('scrolled_past')));
    expect(stays.read(), isA<AsyncData<Object?>>());

    // Coming back to it starts over.
    final again = watch('scrolled_past');
    await pumpEventQueue();
    expect(again.read(), isA<AsyncData<Object?>>());
  });
}
