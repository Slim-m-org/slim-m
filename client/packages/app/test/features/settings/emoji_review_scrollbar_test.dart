// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The review list's overlay scrollbar must not sit over a row's remove button.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_add_review.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_bulk_plan.dart';
import 'package:slimm_design_system/design_system.dart';

import 'emoji_add_harness.dart' show emojiTestPng;

void main() {
  testWidgets('the scrollbar band stays clear of the remove buttons', (
    tester,
  ) async {
    final items = [
      for (var i = 0; i < 23; i++)
        EmojiReviewItem(
          PlannedEmojiUpload(
            fileName: 'pack$i.png',
            name: 'pack$i',
            bytes: emojiTestPng,
          ),
        ),
    ];
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 460,
              child: EmojiReviewList(
                items: items,
                problems: List.filled(items.length, null),
                scroll: scroll,
                enabled: true,
                onChanged: () {},
                onRemove: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    final list = tester.getRect(
      find.byKey(const ValueKey('emoji-review-list')),
    );
    final button = tester.getRect(
      find.byKey(const ValueKey('emoji-remove-pack0.png')),
    );
    const scrollbarBand = AppSpacing.s8 + 2;
    expect(list.right - button.right, greaterThanOrEqualTo(scrollbarBand));
  });
}
