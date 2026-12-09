// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A file that was never an emoji candidate is not a failed emoji.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_add_summary.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_bulk_plan.dart';
import 'package:slimm_design_system/design_system.dart';

EmojiAddResult _ok(String name) => EmojiAddResult(
  upload: PlannedEmojiUpload(
    fileName: '$name.png',
    name: name,
    bytes: const [],
  ),
);

Future<void> _pump(
  WidgetTester tester, {
  required List<EmojiAddResult> succeeded,
  required List<EmojiAddResult> failed,
  required List<SkippedZipEntry> skipped,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildTheme(Brightness.light, AppTokens.light),
    home: Scaffold(
      body: EmojiAddSummary(
        succeeded: succeeded,
        failed: failed,
        skipped: skipped,
      ),
    ),
  ),
);

void main() {
  testWidgets('skipped non-images do not turn a full success into a warning', (
    tester,
  ) async {
    await _pump(
      tester,
      succeeded: [
        for (final n in ['a', 'b', 'c', 'd']) _ok(n),
      ],
      failed: const [],
      skipped: const [
        SkippedZipEntry(
          fileName: 'readme.txt',
          reason: 'not a PNG, JPEG, GIF or WEBP image',
        ),
      ],
    );

    expect(find.text('Added 4 emoji.'), findsOneWidget);
    expect(
      tester
          .widget<AppCallout>(find.byWidgetPredicate((w) => w is AppCallout))
          .tone,
      AppCalloutTone.accent,
    );
    expect(find.textContaining('readme.txt'), findsOneWidget);
  });
}
