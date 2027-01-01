// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The soundboard of a Space that copied a Discord server with hundreds of
/// sounds: only the tiles near the view are built, and a search finds the rest.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/soundboard_clips.dart';
import 'package:slimm_app/src/features/voice/widgets/soundboard_button.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'user-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

final _json = {'content-type': 'application/json'};

/// As long as a name may be, with no place to break it.
const _unbroken = 'WHATDIDYOUJUSTSAYABOUTMYTROMBONE';

List<Map<String, Object?>> _clips(int count) => [
  for (var i = 0; i < count; i++)
    {
      'id': 'c$i',
      'name': i == 1 ? _unbroken : 'sound $i',
      'duration_ms': 1000,
      'created_at': i,
    },
];

/// Opens the soundboard of [count] clips and returns the plays the server was asked for.
Future<List<String>> _open(
  WidgetTester tester, {
  required int count,
  double width = 1280,
}) async {
  final plays = <String>[];
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        mockApiOverride((request) async {
          final path = request.url.path;
          if (path == '/soundboard') {
            return http.Response(
              jsonEncode(_clips(count)),
              200,
              headers: _json,
            );
          }
          if (path.endsWith('/play')) {
            plays.add(path.split('/').reversed.elementAt(1));
            return http.Response('', 204);
          }
          return http.Response('{}', 404);
        }),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: SoundboardButton(channelId: 'c1'),
            ),
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
  await tester.tap(find.byTooltip('Soundboard'));
  await pumpFrames(tester, frames: 20);
  return plays;
}

Finder _tile(int i) => find.byKey(ValueKey('c$i'), skipOffstage: false);

Finder get _search => find.byWidgetPredicate(
  (w) => w is AppInput && w.placeholder == 'Search clips',
);

int _built(int count) => [
  for (var i = 0; i < count; i++)
    if (_tile(i).evaluate().isNotEmpty) i,
].length;

void main() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at $width 300 clips build only the tiles near the view', (
      tester,
    ) async {
      await _open(tester, count: 300, width: width);
      expect(tester.takeException(), isNull);
      expect(_built(300), inInclusiveRange(15, 60));

      final name = tester.renderObject<RenderParagraph>(find.text(_unbroken));
      expect(name.didExceedMaxLines, isFalse, reason: 'the name is whole');
      expect(
        name.size.width,
        lessThanOrEqualTo(tester.getSize(_tile(1)).width),
      );

      final grid = Scrollable.of(tester.element(_tile(0))).position;
      grid.jumpTo(grid.maxScrollExtent);
      await tester.pump();
      grid.jumpTo(grid.maxScrollExtent);
      await tester.pump();
      expect(_tile(299), findsOneWidget);
      expect(_built(300), lessThan(60));
    });

    testWidgets('at $width a search finds a clip and nothing moves', (
      tester,
    ) async {
      await _open(tester, count: 300, width: width);
      final field = tester.getRect(_search);
      final grid = Scrollable.of(tester.element(_tile(0))).position;
      grid.jumpTo(900);
      await tester.pump();

      await tester.enterText(_search, ' SOUND 29');
      await pumpFrames(tester);
      expect(tester.getRect(_search), field, reason: 'the menu keeps its size');
      expect(_built(300), 11, reason: '29 and 290 to 299');
      expect(tester.getRect(_tile(29)).top, greaterThan(field.bottom));

      await tester.enterText(_search, 'vuvuzela');
      await pumpFrames(tester);
      expect(find.text('No matches.'), findsOneWidget);
      expect(tester.getRect(_search), field);
      expect(_built(300), 0);
    });
  }

  testWidgets('Enter plays the first match, which is marked', (tester) async {
    final plays = await _open(tester, count: 40);
    await tester.showKeyboard(_search);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpFrames(tester);
    expect(plays, isEmpty, reason: 'nothing was searched for');

    await tester.enterText(_search, 'trombone');
    await pumpFrames(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitUntil(tester, () => plays.isNotEmpty);
    expect(plays, ['c1']);
  });

  testWidgets("a phone keyboard's Done key plays nothing", (tester) async {
    final plays = await _open(tester, count: 40, width: 390);
    await tester.enterText(_search, 'trombone');
    await pumpFrames(tester);
    expect(_built(40), 1);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpFrames(tester);
    expect(plays, isEmpty);
  });

  testWidgets('a few clips have no search', (tester) async {
    await _open(tester, count: soundboardSearchFrom);
    expect(_search, findsNothing);
    expect(_built(soundboardSearchFrom), soundboardSearchFrom);
  });

  testWidgets('a clip that did not sound is named in the open picker', (
    tester,
  ) async {
    await _open(tester, count: 3);
    final container = ProviderScope.containerOf(tester.element(_tile(0)));
    final failed = container.read(failedClipProvider.notifier);
    failed.state = (id: 'c2', wasLoaded: true);
    await tester.pump();
    expect(find.text('This device could not play sound 2.'), findsOneWidget);
    failed.state = (id: 'c0', wasLoaded: false);
    await tester.pump();
    expect(find.text('Could not load sound 0. Try again.'), findsOneWidget);
  });
}
