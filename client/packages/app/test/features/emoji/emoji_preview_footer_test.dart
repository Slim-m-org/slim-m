// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The emoji preview strip with large letters.
library;

import 'package:emojis/emoji.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_catalog.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_preview_footer.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  for (final scale in [1.0, 1.43, 2.0]) {
    testWidgets('the previewed emoji is whole at $scale times the letters', (
      tester,
    ) async {
      final entry = UnicodeEmoji(Emoji.byChar('\u{1F600}')!);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SizedBox(
                width: 300,
                child: EmojiPreviewFooter(emoji: entry),
              ),
            ),
          ),
        ),
      );

      final glyph = find.text(entry.emoji.char);
      expect(tester.getSize(glyph).width, lessThanOrEqualTo(AppSizes.icon24));
      expect(tester.takeException(), isNull);
    });
  }
}
