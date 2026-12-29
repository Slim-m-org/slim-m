// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Without the right to react, a chip can still take your own reaction off,
/// and nothing else.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/reactions_row.dart';
import 'package:slimm_design_system/design_system.dart';

const _reactions = [
  api.ReactionSummary(emoji: 'mine', count: 2, reacted: true),
  api.ReactionSummary(emoji: 'theirs', count: 1, reacted: false),
];

void main() {
  Future<List<String>> tapped(
    WidgetTester tester, {
    required bool canReact,
  }) async {
    final taps = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: ReactionsRow(
              reactions: _reactions,
              canReact: canReact,
              onReactionTap: (r) => taps.add(r.emoji),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('mine'));
    await tester.tap(find.text('theirs'));
    await tester.pump();
    return taps;
  }

  testWidgets('control: with the right both can be tapped', (tester) async {
    expect(await tapped(tester, canReact: true), ['mine', 'theirs']);
  });

  testWidgets('without it only your own can', (tester) async {
    expect(await tapped(tester, canReact: false), ['mine']);
    expect(find.bySemanticsLabel(RegExp('theirs reaction')), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('theirs.*tap to react')),
      findsNothing,
      reason: 'it must not invite a tap that does nothing',
    );
  });
}
