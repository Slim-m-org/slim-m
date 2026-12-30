// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How often a server in trouble is asked for emoji, and what the kept list leaves behind.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/providers/kept_emoji_list.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/session_media_caches.dart';

const _tokens = api.TokenPair(
  userId: 'u1',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 9999999999999,
);

ProviderContainer _app(
  Future<http.Response> Function(http.Request) answer, {
  api.SessionStore? session,
}) => ProviderContainer(
  overrides: [
    liveEventsProvider.overrideWithValue(const Stream.empty()),
    sessionProvider.overrideWithValue(
      session ?? api.SessionStore(tokens: _tokens),
    ),
    apiProvider.overrideWith(
      (ref) => api.SlimmApi(
        baseUrl: Uri.parse('http://localhost:8080'),
        session: ref.watch(sessionProvider),
        httpClient: MockClient(answer),
      ),
    ),
  ],
);

const _one = '[{"id":"e1","name":"party","uploader_id":null,"created_at":1}]';

http.Response _failed(int status) =>
    http.Response('{"error":"internal server error"}', status);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final cells in [1, 40]) {
    test(
      '$cells pictures the server cannot read, on screen for ten minutes',
      () {
        fakeAsync((async) {
          var asked = 0;
          final app = _app((request) async {
            asked++;
            return _failed(500);
          });
          final subs = [
            for (var i = 0; i < cells; i++)
              app.listen(customEmojiImageProvider('e$i'), (_, _) {}),
          ];
          async.elapse(const Duration(minutes: 10));
          for (final sub in subs) {
            sub.close();
          }
          app.dispose();
          async.elapse(const Duration(minutes: 1));
          expect(asked / cells, lessThan(15));
        });
      },
    );
  }

  test('a picture the server no longer has is asked for once', () {
    fakeAsync((async) {
      var asked = 0;
      final app = _app((request) async {
        asked++;
        return _failed(404);
      });
      app.listen(customEmojiImageProvider('e1'), (_, _) {});
      async.elapse(const Duration(minutes: 10));
      expect(asked, 1);
      app.dispose();
      async.elapse(const Duration(minutes: 1));
    });
  });

  test('an hour of outage asks for the list a bounded number of times', () {
    fakeAsync((async) {
      final at = <int>[];
      final app = _app((request) async {
        at.add(async.elapsed.inSeconds);
        throw http.ClientException('refused', request.url);
      });
      app.listen(customEmojiIndexProvider, (_, _) {});
      async.elapse(const Duration(hours: 1));
      expect(at.length, lessThan(65));
      app.dispose();
      async.elapse(const Duration(minutes: 5));
    });
  });

  test('a bot emoji newer than the kept list is not called removed', () async {
    final prefsApp = _app((_) async => http.Response(_one, 200));
    prefsApp.listen(customEmojiIndexProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    prefsApp.dispose();
    final app = _app((r) async => throw http.ClientException('refused', r.url));
    addTearDown(app.dispose);
    app.listen(customEmojiIndexProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(app.read(customEmojiIndexProvider), {'party': 'e1'});
    expect(app.read(unknownBotEmojiProvider), 'emoji');
  });

  test('a list that lands after the sign-out is not kept', () async {
    final session = api.SessionStore(tokens: _tokens);
    final slow = Completer<http.Response>();
    final app = _app((_) => slow.future, session: session);
    addTearDown(app.dispose);
    app.listen(customEmojiIndexProvider, (_, _) {});
    final prefs = await app.read(preferencesProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    session.clear();
    await clearSessionMediaCaches(app.read);
    slow.complete(http.Response(_one, 200));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(keptEmojiList(prefs, app.read(serverUrlProvider)), isNull);
  });

  test('a broken kept list is passed over and replaced', () async {
    for (final broken in ['', '{', '{}', '[1]', '[null]', '[{"id":3}]']) {
      final app = _app((_) async => http.Response(_one, 200));
      final prefs = await app.read(preferencesProvider.future);
      final server = app.read(serverUrlProvider);
      await keepEmojiList(prefs, server, const []);
      final key = prefs.getKeys().single;
      await prefs.setString(key, broken);
      expect(keptEmojiList(prefs, server), isNull, reason: broken);
      app.listen(customEmojiIndexProvider, (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(app.read(customEmojiIndexProvider), {'party': 'e1'});
      expect(jsonDecode(prefs.getString(key)!), hasLength(1));
      app.dispose();
      await prefs.clear();
    }
  });

  test(
    'a kept list never stands over the answer, nor comes back after it',
    () async {
      final first = _app((_) async => http.Response(_one, 200));
      first.listen(customEmojiIndexProvider, (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      first.dispose();
      var isAway = false;
      final app = _app((request) async {
        if (isAway) throw http.ClientException('refused', request.url);
        return http.Response('[]', 200);
      });
      addTearDown(app.dispose);
      app.listen(customEmojiIndexProvider, (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(app.read(customEmojiIndexProvider), isEmpty);
      isAway = true;
      app.invalidate(customEmojiIndexProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(app.read(customEmojiIndexProvider), isEmpty);
      final prefs = await app.read(preferencesProvider.future);
      expect(keptEmojiList(prefs, app.read(serverUrlProvider)), isEmpty);
    },
  );
}
