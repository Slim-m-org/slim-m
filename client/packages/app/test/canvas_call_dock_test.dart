// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The dock's own composition (decision 0148): above phone width it is the call pill and nothing else,
/// whatever the canvas holds; the tools, undo and the overflow are drawn elsewhere.
/// Real hit testing at phone width is `canvas_call_dock_touch_reach_test.dart`.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_call_dock.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_card.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tools_row.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_call_controls.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';

import 'support/canvas_call_dock_fixtures.dart';

final _inDock = find.descendant(
  of: find.bySubtype<CanvasCallDock>(),
  matching: find.bySubtype<FloatingDockCard>(),
);

void main() {
  testWidgets('with only a call, the dock draws call controls and no '
      'canvas tools', (tester) async {
    await pumpCanvasCallDock(tester, withCall: true);

    expect(find.bySubtype<CallControls>(), findsOneWidget);
    expect(find.bySubtype<CanvasToolsRow>(), findsNothing);
    expect(find.bySubtype<CanvasToolCard>(), findsNothing);
  });

  testWidgets('with only a canvas open there is no dock at all', (
    tester,
  ) async {
    await pumpCanvasCallDock(tester, canvas: buildCanvasDockData());

    expect(_inDock, findsNothing);
    expect(find.bySubtype<CallControls>(), findsNothing);
    expect(find.bySubtype<CanvasToolCard>(), findsOneWidget);
  });

  testWidgets('with both, the dock is the call pill and the tools are a card', (
    tester,
  ) async {
    await pumpCanvasCallDock(
      tester,
      withCall: true,
      canvas: buildCanvasDockData(),
    );

    expect(find.bySubtype<CallControls>(), findsOneWidget);
    expect(_inDock, findsOneWidget);
    expect(
      find.descendant(
        of: find.bySubtype<CanvasCallDock>(),
        matching: find.bySubtype<CanvasToolsRow>(),
      ),
      findsNothing,
      reason: 'no canvas tool sits in the dock',
    );
    expect(find.bySubtype<CanvasToolCard>(), findsOneWidget);
  });

  for (final width in [800.0, 1280.0, 1920.0]) {
    testWidgets('a $width wide pane draws the pill as one row', (tester) async {
      await pumpCanvasCallDock(
        tester,
        withCall: true,
        canvas: buildCanvasDockData(),
        width: width,
      );

      expect(tester.widget<FloatingDockCard>(_inDock).rows, hasLength(1));
    });
  }

  testWidgets('while the activity panel is open the tool card folds '
      'away but undo, the overflow and close stay in the header', (
    tester,
  ) async {
    await pumpCanvasCallDock(
      tester,
      canvas: buildCanvasDockData(activityLogOpen: true),
    );

    expect(find.bySubtype<CanvasToolCard>(), findsNothing);
    expect(find.bySemanticsLabel('Pen'), findsNothing);
    expect(find.bySemanticsLabel('Undo'), findsOneWidget);
    expect(find.bySemanticsLabel('More canvas actions'), findsOneWidget);
    expect(find.bySemanticsLabel('Close canvas'), findsOneWidget);
  });
}
