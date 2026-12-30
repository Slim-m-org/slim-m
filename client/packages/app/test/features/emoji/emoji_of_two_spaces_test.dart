// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Pictures of one Space's emoji while another Space does not answer or refuses.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/providers/providers.dart';

/// One signed-in Space, as the account host makes them: a container of its own.
ProviderContainer _space(
  String address,
  Future<http.Response> Function(http.Request) answer,
) {
  final container = ProviderContainer(
    overrides: [
      serverUrlProvider.overrideWithValue(Uri.parse(address)),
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
      apiProvider.overrideWith(
        (ref) => api.SlimmApi(
          baseUrl: ref.watch(serverUrlProvider),
          session: ref.watch(sessionProvider),
          httpClient: MockClient(answer),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<http.Response> _answers(http.Request request) async =>
    http.Response.bytes([1, 2, 3], 200, headers: {'content-type': 'image/png'});

/// Shows the first pictures of [space], as many as are asked for side by side.
void _show(ProviderContainer space) {
  for (var i = 0; i < emojiImageFetchConcurrencyCap; i++) {
    space.listen(customEmojiImageProvider('e-$i'), (_, _) {});
  }
}

Future<Uint8List> _pictureOf(ProviderContainer space) {
  space.listen(customEmojiImageProvider('mine'), (_, _) {});
  return space
      .read(customEmojiImageProvider('mine').future)
      .timeout(const Duration(seconds: 3));
}

void main() {
  test('control: a Space beside one that answers gets its picture', () async {
    final other = _space('https://other.example', _answers);
    final mine = _space('https://mine.example', _answers);
    _show(other);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await _pictureOf(mine), [1, 2, 3]);
  });

  test('a Space that does not answer holds up no other', () async {
    final hanging = Completer<http.Response>();
    addTearDown(() => hanging.complete(http.Response('', 503)));
    final other = _space('https://other.example', (_) => hanging.future);
    final mine = _space('https://mine.example', _answers);
    _show(other);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await _pictureOf(mine), [1, 2, 3]);
  });

  test('a Space that says to wait holds up no other', () async {
    final other = _space(
      'https://other.example',
      (_) async => http.Response(
        '{"error":"rate limited","retry_after_seconds":8}',
        429,
        headers: {'retry-after': '8'},
      ),
    );
    final mine = _space('https://mine.example', _answers);
    _show(other);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await _pictureOf(mine), [1, 2, 3]);
  });
}
