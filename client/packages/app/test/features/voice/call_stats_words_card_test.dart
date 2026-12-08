// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Filler words card lists the caller's whole vocabulary densely and
/// filters it live by search and by the fillers-only switch.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/widgets/call_stats_words_card.dart';
import 'package:slimm_design_system/design_system.dart';

const _fillers = api.CallStatsFillers(
  total: 5,
  per100Words: 2.5,
  phrases: [api.CallStatsPhrase(phrase: 'you know', count: 5)],
);

final _vocabulary = [
  const api.CallStatsWord(word: 'the', count: 90, filler: false),
  const api.CallStatsWord(word: 'um', count: 5, filler: true),
  for (var i = 0; i < 40; i++)
    api.CallStatsWord(word: 'word$i', count: 40 - i, filler: false),
];

Future<void> _mount(
  WidgetTester tester, {
  List<api.CallStatsWord>? vocabulary,
}) async {
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: CallStatsWordsCard(
            fillers: _fillers,
            vocabulary: vocabulary ?? _vocabulary,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('shows words beyond the fillers, two to a row and dense', (
    tester,
  ) async {
    await _mount(tester);
    expect(find.text('the'), findsOneWidget);
    expect(find.text('word0'), findsOneWidget);
    final first = tester.getRect(find.text('the'));
    final second = tester.getRect(find.text('um'));
    expect(second.top, first.top, reason: 'two words share a row');
    final next = tester.getRect(find.text('word0'));
    expect(next.top - first.top, lessThanOrEqualTo(28));
  });

  testWidgets('search filters the whole vocabulary live', (tester) async {
    await _mount(tester);
    await tester.enterText(find.byKey(CallStatsWordsCard.searchKey), 'word3');
    await tester.pump();
    expect(find.text('word30'), findsOneWidget);
    expect(find.text('word4'), findsNothing);
    expect(find.text('the'), findsNothing);
    await tester.enterText(find.byKey(CallStatsWordsCard.searchKey), 'zzz');
    await tester.pump();
    expect(find.text('No words match.'), findsOneWidget);
  });

  testWidgets('Fillers lists only the filler words', (tester) async {
    await _mount(tester);
    await tester.tap(find.text('Fillers'));
    await tester.pump();
    expect(find.text('um'), findsOneWidget);
    expect(find.text('the'), findsNothing);
  });

  testWidgets('a server without a vocabulary falls back to its fillers', (
    tester,
  ) async {
    await _mount(tester, vocabulary: const []);
    expect(find.text('you know'), findsOneWidget);
  });
}
