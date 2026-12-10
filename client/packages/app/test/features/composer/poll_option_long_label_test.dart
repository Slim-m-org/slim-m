// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A long option label wraps and stays readable in full on a phone, before and
/// after anyone has voted.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/poll_view.dart';
import 'package:slimm_design_system/design_system.dart';

const _long =
    'A potato with a very long option label that wraps onto two lines';

api.Poll _poll({required bool voted}) => api.Poll(
  question: 'Which?',
  options: [
    api.PollOption(position: 0, label: _long, votes: voted ? 2 : 0),
    api.PollOption(position: 1, label: 'Short', votes: voted ? 1 : 0),
  ],
  totalVotes: voted ? 3 : 0,
  votedOption: voted ? 0 : null,
  closeAt: null,
  closed: false,
);

Future<void> _pump(WidgetTester tester, {required bool voted}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (_, child) => ProviderScope(child: child!),
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: PollView(
          poll: _poll(voted: voted),
          onVote: (_) {},
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  for (final voted in [false, true]) {
    testWidgets('a long option is shown in full ${voted ? 'after' : 'before'} '
        'voting at 360 px', (tester) async {
      await _pump(tester, voted: voted);

      final label = find.text(_long, findRichText: true);
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      expect(paragraph.didExceedMaxLines, isFalse);

      final row = find.ancestor(
        of: label,
        matching: find.byWidgetPredicate(
          (w) => w is Container && w.clipBehavior == Clip.antiAlias,
        ),
      );
      final rowRect = tester.getRect(row.first);
      final labelRect = tester.getRect(label);
      expect(labelRect.top, greaterThanOrEqualTo(rowRect.top));
      expect(labelRect.bottom, lessThanOrEqualTo(rowRect.bottom));
    });
  }
}
