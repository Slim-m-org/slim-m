// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Naming a channel with `#` in the real channel screen: what is offered, what
/// the field shows, and what is posted.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_strip.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';

const _lounge = '00000000-0000-7000-8000-000000000001';
const _random = '00000000-0000-7000-8000-000000000002';
const _talk = '00000000-0000-7000-8000-000000000003';
const _dm = '00000000-0000-7000-8000-000000000004';

const _tokens = api.TokenPair(
  userId: 'bob',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

final _field = find.bySubtype<TextField>();
final _list = find.bySubtype<ComposerAutocomplete>();
final _strip = find.bySubtype<ComposerAutocompleteStrip>();

Finder _row(Finder offers, String name) =>
    find.descendant(of: offers, matching: find.text(name));

class _Screen {
  _Screen(this.tester, this.posted, this.container);

  final WidgetTester tester;
  final List<String> posted;
  final ProviderContainer container;

  String get text => tester.widget<TextField>(_field).controller!.text;

  Future<void> type(String text) async {
    await tester.enterText(_field, text);
    await pumpFrames(tester);
  }

  Future<void> press(LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await pumpFrames(tester);
  }

  Future<void> show(String channelId) async {
    await tester.pumpWidget(_app(container, channelId));
    await pumpFrames(tester, frames: 15);
  }
}

Widget _app(ProviderContainer container, String channelId) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: ChannelScreen(channelId: channelId)),
      ),
    );

Future<_Screen> _open(
  WidgetTester tester, {
  String channel = _lounge,
  Size size = const Size(1000, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await store.upsertChannels([
    const api.Channel(id: _lounge, name: 'lounge', kind: 'text', createdAt: 0),
    const api.Channel(id: _random, name: 'random', kind: 'text', createdAt: 1),
    const api.Channel(
      id: _talk,
      name: 'Game Night',
      kind: 'voice',
      createdAt: 2,
    ),
    const api.Channel(id: _dm, name: 'Ann', kind: 'dm', createdAt: 3),
  ]);

  final posted = <String>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      storeProvider.overrideWith((ref) async => store),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      mockApiOverride((request) async {
        if (request.method == 'POST' &&
            request.url.path.endsWith('/messages')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          posted.add(body['content'] as String);
        }
        return http.Response(
          jsonEncode([]),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  final screen = _Screen(tester, posted, container);
  await screen.show(channel);
  await tester.tap(_field);
  await tester.pump();
  return screen;
}

/// Lets the send finish and drops the tree before the store closes.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await pumpFrames(tester, frames: 5);
}

void main() {
  testWidgets('picked by keyboard, shown by name, posted by id', (
    tester,
  ) async {
    final screen = await _open(tester);
    await screen.type('meet in #');
    expect(_row(_list, 'lounge'), findsOneWidget);
    expect(_row(_list, 'Ann'), findsNothing, reason: 'a DM is not a channel');

    await screen.press(LogicalKeyboardKey.arrowDown);
    await screen.press(LogicalKeyboardKey.enter);
    expect(screen.text, 'meet in #random ');
    expect(screen.posted, isEmpty);

    await screen.press(LogicalKeyboardKey.enter);
    expect(screen.posted, ['meet in <#$_random>']);
    await _close(tester);
  });

  testWidgets('picked by touch from the phone strip', (tester) async {
    final screen = await _open(tester, size: const Size(390, 844));
    await screen.type('#nig');
    await tester.tap(_row(_strip, 'Game Night'));
    await pumpFrames(tester);
    expect(screen.text, '#Game Night ');

    await screen.press(LogicalKeyboardKey.enter);
    expect(screen.posted, ['<#$_talk>']);
    await _close(tester);
  });

  testWidgets('offered in a direct message, where the chip still resolves', (
    tester,
  ) async {
    final screen = await _open(tester, channel: _dm);
    await screen.type('#lou');
    expect(_row(_list, 'lounge'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a heading, a number, a colour and code are sent untouched', (
    tester,
  ) async {
    final screen = await _open(tester);
    await screen.type('#');
    expect(_row(_list, 'lounge'), findsOneWidget);
    await screen.type('# ');
    expect(_row(_list, 'lounge'), findsNothing);
    expect(screen.text, '# ');

    const untouched = [
      '# Title',
      'fixes #123',
      'paint it #ff8800',
      'C#',
      'see x.example/a#random',
      'run `#random`',
    ];
    for (final text in untouched) {
      await screen.type(text);
      await screen.press(LogicalKeyboardKey.enter);
    }
    expect(screen.posted, untouched);
    await _close(tester);
  });

  testWidgets('a pasted name links without the list ever opening', (
    tester,
  ) async {
    final screen = await _open(tester);
    await screen.type('see ');
    await screen.type('see #random now');
    expect(_row(_list, 'random'), findsNothing);
    await screen.press(LogicalKeyboardKey.enter);
    expect(screen.posted, ['see <#$_random> now']);
    await _close(tester);
  });

  testWidgets('a draft keeps its pick across a channel switch', (tester) async {
    final screen = await _open(tester);
    await screen.type('later #nig');
    await screen.press(LogicalKeyboardKey.tab);
    await screen.show(_random);
    await screen.show(_lounge);
    expect(screen.text, 'later #Game Night ');

    await tester.tap(_field);
    await tester.pump();
    await screen.press(LogicalKeyboardKey.enter);
    expect(screen.posted, ['later <#$_talk>']);
    await _close(tester);
  });
}
