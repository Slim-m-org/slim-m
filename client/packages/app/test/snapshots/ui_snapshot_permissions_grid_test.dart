// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Channel settings with the permissions grid populated: one role column and
/// three members, each holding a mix of allow and deny, at phone and desktop
/// in both themes. Split out so `ui_snapshot_settings_test.dart` keeps its
/// budget.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart' show kCompactWidth;

import '../support/permissions_grid_fixture.dart';
import '../ui_snapshot_support.dart';

void main() {
  setUpAll(loadRealFonts);

  for (final theme in const [darkAndLight]) {
    for (final viewport in phoneAndDesktop) {
      testWidgets('channel-permissions-grid at $viewport ($theme) fits', (
        tester,
      ) async {
        await renderSurface(
          tester,
          '/settings/channel',
          viewport,
          theme,
          'channel-permissions-grid-$viewport-$theme',
          overrides: [permissionsGridOverride],
        );
      });
    }
  }

  // Every row in one tall picture, for eyes only: the geometry is asserted in the row fit test.
  for (final scale in [
    if (writingSnapshots) ...[1.0, 1.5, 2.0],
  ]) {
    for (final width in const [320, 390, 430, 955, 1280]) {
      final viewport = width < kCompactWidth ? 'phone-portrait' : 'desktop';
      testWidgets('permission rows at $width, letters x$scale', (tester) async {
        final name = 'permission-rows-$width-x$scale';
        await renderSurface(
          tester,
          '/settings/channel',
          viewport,
          'dark',
          name,
          textScaler: TextScaler.linear(scale),
          overrides: [permissionsGridOverride],
          // The chat behind the panel reloads on the resize.
          knownTransient: true,
          afterSettle: (tester) async {
            tester.view.physicalSize = Size(width.toDouble(), 2600);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            await Scrollable.ensureVisible(tester.element(find.text('Allow')));
            await tester.pump(const Duration(milliseconds: 350));
          },
        );
      });
    }
  }
}
