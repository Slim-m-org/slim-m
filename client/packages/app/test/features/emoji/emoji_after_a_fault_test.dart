// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Custom emoji in a message after one request failed, and with the server away.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/providers/emoji_image_cache.dart';
import 'package:slimm_app/src/features/emoji/providers/kept_emoji_list.dart';
import 'package:slimm_app/src/features/emoji/widgets/custom_emoji_image.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/session_media_caches.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_design_system/design_system.dart';

final _png = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  ),
);

const _party = '0190f1c2-7a3b-7c3e-8f00-1234567890ab';

class _Disk implements EmojiImageCache {
  final held = <String, Uint8List>{};

  @override
  Future<Uint8List?> read(String emojiId) async => held[emojiId];

  @override
  Future<void> write(String emojiId, Uint8List bytes) async =>
      held[emojiId] = bytes;

  @override
  Future<void> removeWithPrefix(String prefix) async {}
}

/// What the server says: the next answers of a path from [faults], else the real one.
class _Server {
  final faults = <String, List<http.Response>>{};
  final asked = <String, int>{};
  bool isAway = false;

  late final client = MockClient((request) async {
    final path = request.url.path;
    asked.update(path, (n) => n + 1, ifAbsent: () => 1);
    if (isAway) throw http.ClientException('Connection refused', request.url);
    if (faults[path] case final next? when next.isNotEmpty) {
      return next.removeAt(0);
    }
    return path == '/emoji'
        ? http.Response(
            '[{"id":"$_party","name":"party","uploader_id":null,"created_at":1}]',
            200,
          )
        : http.Response.bytes(
            _png,
            200,
            headers: {'content-type': 'image/png'},
          );
  });
}

http.Response _tooMany() => http.Response(
  '{"error":"rate limited","retry_after_seconds":1}',
  429,
  headers: {'retry-after': '1'},
);

http.Response _failed(int status) =>
    http.Response('{"error":"internal server error"}', status);

ProviderContainer _app(_Server server, _Disk disk) => ProviderContainer(
  overrides: [
    liveEventsProvider.overrideWithValue(const Stream.empty()),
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
    emojiImageCacheProvider.overrideWithValue(disk),
    apiProvider.overrideWith(
      (ref) => api.SlimmApi(
        baseUrl: Uri.parse('http://localhost:8080'),
        session: ref.watch(sessionProvider),
        httpClient: server.client,
      ),
    ),
  ],
);

class _Said extends ConsumerWidget {
  const _Said();

  @override
  Widget build(BuildContext context, WidgetRef ref) => MessageBody(
    content: 'look :party: here',
    knownUsernames: const {},
    customEmoji: ref.watch(customEmojiIndexProvider),
  );
}

Future<void> _open(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: _Said()),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Five minutes of nothing else happening, in small steps.
Future<void> _wait(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(seconds: 3));
  }
}

final _picture = find.byWidgetPredicate(
  (w) => w is CustomEmojiImage && w.emojiId == _party,
);

final _bare = find.textContaining(':party:', findRichText: true);

/// A drawn picture rather than the missing-picture sign or the waiting tile.
final _drawn = find.descendant(
  of: _picture,
  matching: find.byWidgetPredicate((w) => w is Image && w.width == null),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('control: a message draws its emoji', (tester) async {
    final container = _app(_Server(), _Disk());
    addTearDown(container.dispose);
    await _open(tester, container);
    expect(_picture, findsOneWidget);
    expect(_drawn, findsOneWidget);
  });

  testWidgets('control: a picture refused for a while is drawn later', (
    tester,
  ) async {
    final server = _Server()
      ..faults['/emoji/$_party/image'] = [
        for (var i = 0; i < 5; i++) _tooMany(),
      ];
    final container = _app(server, _Disk());
    addTearDown(container.dispose);
    await _open(tester, container);
    await _wait(tester);
    expect(_drawn, findsOneWidget);
  });

  for (final (what, answer) in [
    ('refused as too many', _tooMany()),
    ('failed', _failed(500)),
    ('shed', _failed(503)),
  ]) {
    testWidgets('the list $what once is read again', (tester) async {
      final server = _Server()..faults['/emoji'] = [answer];
      final container = _app(server, _Disk());
      addTearDown(container.dispose);
      await _open(tester, container);
      await _wait(tester);
      expect(server.asked['/emoji'], greaterThan(1));
      expect(_picture, findsOneWidget);
      expect(_bare, findsNothing);
    });
  }

  testWidgets('control: a reconnect reads a failed list again', (tester) async {
    // A refusal, which nothing else asks again about.
    final server = _Server()..faults['/emoji'] = [_failed(403)];
    final container = _app(server, _Disk());
    addTearDown(container.dispose);
    await _open(tester, container);
    container.read(syncResyncProvider.notifier).state++;
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(_picture, findsOneWidget);
  });

  testWidgets('a picture that failed once with a server error is asked again', (
    tester,
  ) async {
    final server = _Server()..faults['/emoji/$_party/image'] = [_failed(500)];
    final container = _app(server, _Disk());
    addTearDown(container.dispose);
    await _open(tester, container);
    await _wait(tester);
    expect(_drawn, findsOneWidget);
  });

  testWidgets('an app started with the server away draws what it knew', (
    tester,
  ) async {
    final server = _Server();
    final disk = _Disk();
    final first = _app(server, disk);
    await _open(tester, first);
    expect(_drawn, findsOneWidget);
    expect(disk.held, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    first.dispose();

    server.isAway = true;
    final second = _app(server, disk);
    // The control: the picture itself is still at hand.
    expect(await second.read(customEmojiImageProvider(_party).future), _png);
    await _open(tester, second);
    expect(_bare, findsNothing);
    expect(_picture, findsOneWidget);
    // Disposed here, with the retry still waiting.
    await tester.pumpWidget(const SizedBox());
    second.dispose();
  });

  testWidgets('a list the server refuses for good is not asked for again', (
    tester,
  ) async {
    final server = _Server()..faults['/emoji'] = [_failed(403)];
    final container = _app(server, _Disk());
    addTearDown(container.dispose);
    await _open(tester, container);
    await _wait(tester);
    expect(server.asked['/emoji'], 1);
  });

  testWidgets('the kept list goes with the sign-out', (tester) async {
    final container = _app(_Server(), _Disk());
    addTearDown(container.dispose);
    await _open(tester, container);
    final prefs = await container.read(preferencesProvider.future);
    final at = container.read(serverUrlProvider);
    expect(keptEmojiList(prefs, at)?.single.name, 'party');
    await clearSessionMediaCaches(container.read);
    expect(keptEmojiList(prefs, at), isNull);
  });
}
