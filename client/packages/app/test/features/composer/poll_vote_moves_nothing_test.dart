// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A vote leaves every option where it was, so a quick second tap lands on
/// the answer it was meant for; and what stands on the bar reads in every
/// theme. With the real faces, since a label wraps by its glyphs.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/poll_option_row.dart';
import 'package:slimm_app/src/features/composer/widgets/poll_view.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_fonts.dart';

const _labels = [
  'Wednesday',
  "Any evening after eight o'clock, if the trains run",
  'Saturday afternoon',
  'Friday evening at the usual place near the station',
  'Not this month',
  'Whatever suits all of the others best',
];

enum _Kind { one, several, ranked }

api.Poll _poll(_Kind kind, {int? vote}) => api.Poll(
  question: 'Which evenings suit you for the long campaign?',
  options: [
    for (final (i, label) in _labels.indexed)
      api.PollOption(position: i, label: label, votes: i == vote ? 1 : 0),
  ],
  totalVotes: vote == null ? 0 : 1,
  votedOption: vote,
  closeAt: DateTime.now().millisecondsSinceEpoch + 5 * 3600 * 1000 + 60000,
  closed: false,
  multiple: kind == _Kind.several,
  votedOptions: vote != null && kind == _Kind.several ? [vote] : const [],
  ranked: kind == _Kind.ranked,
);

/// At the lower edge, as the newest message stands: a card that grows or
/// shrinks under its options moves them too.
Future<void> _pump(
  WidgetTester tester,
  api.Poll poll, {
  double textScale = 1,
  AppTokens tokens = AppTokens.light,
}) async {
  tester.view
    ..physicalSize = const Size(390, 1600)
    ..devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: buildTheme(Brightness.light, tokens),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomLeft,
            child: PollView(poll: poll, onVote: (_) {}, onRank: (_) {}),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

List<Rect> _rows(WidgetTester tester) => [
  for (final label in _labels)
    tester.getRect(
      find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (w) => w is Container && w.clipBehavior == Clip.antiAlias,
        ),
      ),
    ),
];

void main() {
  setUpAll(loadRealFonts);

  for (final textScale in [1.0, 2.0]) {
    for (final kind in [_Kind.one, _Kind.several]) {
      testWidgets('the first vote moves no option (${kind.name}, '
          'text at $textScale)', (tester) async {
        await _pump(tester, _poll(kind), textScale: textScale);
        final before = _rows(tester);
        for (final vote in [0, 1, 3, 5]) {
          await _pump(tester, _poll(kind, vote: vote), textScale: textScale);
          expect(find.text('100%'), findsOneWidget);
          expect(_rows(tester), before, reason: _labels[vote]);
        }
      });
    }

    testWidgets('the first rank moves no option (text at $textScale)', (
      tester,
    ) async {
      await _pump(tester, _poll(_Kind.ranked), textScale: textScale);
      final before = _rows(tester);
      await tester.tap(find.text(_labels[1]));
      await tester.pump();
      expect(find.text('1'), findsOneWidget);
      expect(_rows(tester), before);
    });
  }

  const themes = {
    'light': AppTokens.light,
    'dark': AppTokens.dark,
    'trueBlack': AppTokens.trueBlack,
    'mocha': AppTokens.mocha,
    'soft': AppTokens.soft,
    'forest': AppTokens.forest,
    'halloween': AppTokens.halloween,
  };
  for (final MapEntry(key: name, value: plain) in themes.entries) {
    for (final tokens in [plain, applyHighContrast(plain)]) {
      final said = tokens == plain ? name : '$name with more contrast';
      testWidgets('the share and the marks read on the bar in $said', (
        tester,
      ) async {
        await _pump(tester, _poll(_Kind.several, vote: 0), tokens: tokens);
        final bar = pollBarColors(tokens);
        final drawn = {
          'share': tester.widget<Text>(find.text('100%')).style!.color!,
          for (final icon in [AppIcons.pollLeading, AppIcons.boxMark.on])
            '$icon': tester.widget<Icon>(find.byIcon(icon)).color!,
        };
        for (final MapEntry(key: what, value: color) in drawn.entries) {
          for (final under in [bar.fill, bar.track]) {
            final ratio = contrastRatio(color, under);
            expect(ratio, greaterThanOrEqualTo(4.5), reason: what);
          }
        }
        expect(
          contrastRatio(bar.fill, bar.track),
          greaterThan(1.3),
          reason: 'the bar is still seen',
        );
      });
    }
  }
}
