// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sub pages the settings cleanup moved things onto: Name and look's one
/// save bar and its landing preview, the emoji add page, and the one-sheet "add to
/// the permissions grid" picker.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';

import '../ui_snapshot_support.dart';

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in phoneAndDesktop) {
    testWidgets('name and look with its landing preview at $viewport', (
      tester,
    ) async {
      await renderSurface(
        tester,
        Routes.spaceSettingsPane(SpacePane.look),
        viewport,
        'dark',
        'subpage-customize-$viewport-dark',
        settleNestedResolve: true,
        afterSettle: (tester) => tester.pump(const Duration(milliseconds: 500)),
      );
    });

    testWidgets('emoji add page at $viewport', (tester) async {
      await renderSurface(
        tester,
        Routes.spaceSettingsPane(SpacePane.emoji),
        viewport,
        'dark',
        'subpage-emoji-add-$viewport-dark',
        settleNestedResolve: true,
        afterSettle: (tester) async {
          await tester.tap(find.bySemanticsLabel('Create emoji').first);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        },
      );
    });
  }
}
