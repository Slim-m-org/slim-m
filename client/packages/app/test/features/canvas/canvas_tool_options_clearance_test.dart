// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pen and shape options open as a flyout to the right of the tool card, a gap off its tab and never over the card.
/// A phone opens these as a bottom sheet, so only anchored widths apply.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/canvas_call_dock_fixtures.dart';

void main() {
  for (final width in [800.0, 1280.0, 1920.0]) {
    for (final tool in [CanvasTool.pen, CanvasTool.shape]) {
      testWidgets('the ${tool.name} options open beside the card at $width '
          'wide', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await pumpCanvasCallDock(
          tester,
          withCall: true,
          width: width,
          canvas: buildCanvasDockData(tool: tool),
        );

        final tab = tester.getRect(find.byIcon(AppIcons.chevronRight));
        await tester.tap(find.byIcon(AppIcons.chevronRight));
        await tester.pumpAndSettle();

        final menu = tester.getRect(find.byType(AppMenu));
        expect(
          menu.left - tab.right,
          closeTo(AppSpacing.s4 + 4, 4),
          reason: 'menu $menu, tab $tab',
        );
        expect(menu.bottom, lessThanOrEqualTo(900));
      });
    }
  }
}
