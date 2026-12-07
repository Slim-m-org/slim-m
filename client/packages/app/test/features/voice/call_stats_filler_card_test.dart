// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The filler words card packs the words densely and filters a long list.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/widgets/call_stats_filler_card.dart';
import 'package:slimm_design_system/design_system.dart';

api.CallStatsFillers _fillers(List<String> words) => api.CallStatsFillers(
  total: 40,
  per100Words: 3.4,
  phrases: [
    for (var i = 0; i < words.length; i++)
      api.CallStatsPhrase(phrase: words[i], count: 20 - i),
  ],
);

const _many = [
  'like',
  'you know',
  'um',
  'uh',
  'basically',
  'actually',
  'literally',
  'sort of',
  'i mean',
  'right',
];

Future<void> _mount(WidgetTester tester, List<String> words) async {
  tester.view.physicalSize = const Size(600, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: CallStatsFillerCard(fillers: _fillers(words)),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('ten words take under a third of the old row height', (
    tester,
  ) async {
    await _mount(tester, _many);

    final top = tester.getTopLeft(find.text('like')).dy;
    final bottom = tester.getBottomLeft(find.text('right')).dy;
    expect(bottom - top, lessThan(10 * 56 / 3));
  });

  testWidgets('the filter narrows the words as you type', (tester) async {
    await _mount(tester, _many);

    await tester.enterText(find.byKey(CallStatsFillerCard.filterKey), 'lit');
    await tester.pump();

    expect(find.text('literally'), findsOneWidget);
    expect(find.text('like'), findsNothing);
  });

  testWidgets('a filter nothing matches says so in one line', (tester) async {
    await _mount(tester, _many);

    await tester.enterText(find.byKey(CallStatsFillerCard.filterKey), 'zzz');
    await tester.pump();

    expect(find.text('No words match.'), findsOneWidget);
  });

  testWidgets('a short list has no filter', (tester) async {
    await _mount(tester, _many.take(3).toList());

    expect(find.byKey(CallStatsFillerCard.filterKey), findsNothing);
  });
}
