// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The e2e harness taps the canvas at half its height and 15 to 85 percent of its width
/// (`scripts/lib/e2e_canvas_shapes.py`), in a 795dp pane. The pill there is one row below that line and costs the canvas
/// under 60dp of its 721dp; the tool card hugs the left edge, clear of every tap column.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_call_dock.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_card.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';

import 'support/canvas_call_dock_fixtures.dart';

// The 1280dp e2e window less the channel rail and the members panel.
const _e2ePaneWidth = 795.0;
const _e2ePaneHeight = 721.0;
const _e2eTapFraction = 0.5;
const _e2eLeftTapFraction = 0.15;

void main() {
  testWidgets(
    'the pill in the e2e pane is one row and the tool card leaves the tap '
    'row and columns clear',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpCanvasCallDock(
        tester,
        withCall: true,
        canvas: buildCanvasDockData(canUndo: true),
        width: _e2ePaneWidth,
      );

      final pill = tester.getRect(
        find.descendant(
          of: find.bySubtype<CanvasCallDock>(),
          matching: find.bySubtype<FloatingDockCard>(),
        ),
      );
      final card = tester.getRect(find.byKey(canvasToolCardKey));
      expect(pill.height, lessThan(60), reason: 'one row, not three');
      expect(
        pill.height,
        lessThan(_e2ePaneHeight * (1 - _e2eTapFraction)),
        reason:
            'a taller pill would cover where the e2e harness taps the canvas',
      );
      expect(
        card.right,
        lessThan(_e2ePaneWidth * _e2eLeftTapFraction),
        reason: 'the harness taps at 15 percent of the width and must miss it',
      );
      expect(
        find.bySemanticsLabel(RegExp('^Eraser')),
        findsOneWidget,
        reason: 'the e2e harness locates the tool card by its eraser',
      );
    },
  );
}
