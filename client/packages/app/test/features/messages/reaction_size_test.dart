// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The reaction size setting scales the chips under a message, and standard is
/// a notch larger on a phone.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/reactions_row.dart';
import 'package:slimm_app/src/features/settings/providers/reaction_size.dart';
import 'package:slimm_design_system/design_system.dart';

Future<Size> _chip(WidgetTester tester, ReactionSize size, double width) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: ReactionsRow(
          size: size,
          reactions: const [
            api.ReactionSummary(emoji: '\u{1F44D}', count: 1, reacted: false),
          ],
          onReactionTap: (_) {},
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
  return tester.getSize(find.byWidgetPredicate((w) => w is AppChip));
}

void main() {
  testWidgets('each size is taller than the one before it', (tester) async {
    final heights = <double>[];
    for (final size in ReactionSize.values) {
      heights.add((await _chip(tester, size, 1000)).height);
    }
    for (var i = 1; i < heights.length; i++) {
      expect(heights[i], greaterThan(heights[i - 1]), reason: '$heights');
    }
  });

  testWidgets('standard is larger on a phone than on a desktop', (
    tester,
  ) async {
    final phone = await _chip(tester, ReactionSize.standard, 390);
    final desktop = await _chip(tester, ReactionSize.standard, 1000);
    expect(phone.height, greaterThan(desktop.height));
  });

  testWidgets('a chosen size is no smaller on a phone than a desktop', (
    tester,
  ) async {
    final phone = await _chip(tester, ReactionSize.large, 390);
    final desktop = await _chip(tester, ReactionSize.large, 1000);
    expect(phone.width, desktop.width);
    expect(phone.height, greaterThanOrEqualTo(desktop.height));
  });
}
