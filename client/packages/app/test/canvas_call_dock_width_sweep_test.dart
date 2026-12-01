// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The desktop dock split at every pane width (decision 0148): the call controls fill the pill with nothing clipped,
/// scrolled or overlapped, the tools stay in their card, and the card never meets the pill. Asserted by rect.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/armed_stamp.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_call_dock.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_card.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'support/canvas_call_dock_fixtures.dart';

const _callControls = [
  'Mute',
  'Turn on camera',
  'Share a screen',
  'Leave call',
];
const _tools = ['Pan', 'Pen', 'Note', 'Text', 'Shape', 'Eraser'];

Rect _rect(WidgetTester tester, String label) =>
    tester.getRect(find.bySemanticsLabel(RegExp('^$label')).first);

Future<void> _pumpAt(
  WidgetTester tester,
  double pane,
  CanvasTool tool, {
  bool stamps = false,
}) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await pumpCanvasCallDock(
    tester,
    withCall: true,
    canvas: buildCanvasDockData(canUndo: true, tool: tool),
    width: pane,
    overrides: [canvasStampsSupportedProvider.overrideWithValue(stamps)],
  );
  await tester.pumpAndSettle();
}

void _expectInside(WidgetTester tester, Rect box, List<String> labels) {
  for (var i = 0; i < labels.length; i++) {
    final rect = _rect(tester, labels[i]);
    expect(box.inflate(0.5).contains(rect.topLeft), isTrue, reason: labels[i]);
    expect(
      box.inflate(0.5).contains(rect.bottomRight),
      isTrue,
      reason: labels[i],
    );
    for (var j = i + 1; j < labels.length; j++) {
      expect(
        rect.overlaps(_rect(tester, labels[j])),
        isFalse,
        reason: labels[i],
      );
    }
  }
}

void main() {
  for (final tool in [CanvasTool.pen, CanvasTool.shape, CanvasTool.eraser]) {
    testWidgets('nothing clips, scrolls or overlaps from 600 to 1100 wide '
        '($tool)', (tester) async {
      for (var pane = 1100.0; pane >= 600; pane -= 25) {
        await _pumpAt(tester, pane, tool);
        final pill = tester.getRect(
          find.descendant(
            of: find.bySubtype<CanvasCallDock>(),
            matching: find.bySubtype<FloatingDockCard>(),
          ),
        );
        _expectInside(tester, pill, _callControls);
        _expectInside(tester, tester.getRect(find.byKey(canvasToolCardKey)), [
          ..._tools,
        ]);
        expect(
          tester.getRect(find.byKey(canvasToolCardKey)).overlaps(pill),
          isFalse,
          reason: 'the tool card meets the pill at pane $pane',
        );
        for (final s in tester.stateList<ScrollableState>(
          find.descendant(
            of: find.bySubtype<CanvasCallDock>(),
            matching: find.bySubtype<Scrollable>(),
          ),
        )) {
          expect(s.position.maxScrollExtent, 0, reason: 'scrolls at $pane');
        }
      }
    });
  }

  testWidgets('the stamp and its tab fit the card too', (tester) async {
    await _pumpAt(tester, 800, CanvasTool.pen, stamps: true);
    final card = tester.getRect(find.byKey(canvasToolCardKey));
    final stamp = tester.getRect(find.bySemanticsLabel(RegExp('^Stamp')).first);
    expect(card.contains(stamp.topLeft), isTrue);
    expect(card.contains(stamp.bottomRight), isTrue);
  });

  testWidgets('the card hugs the left edge and the pill is one short row', (
    tester,
  ) async {
    await _pumpAt(tester, 795, CanvasTool.pen);
    final card = tester.getRect(find.byKey(canvasToolCardKey));
    expect(card.left, lessThan(AppSpacing.s12 + 1));
    final pill = tester.getRect(
      find.descendant(
        of: find.bySubtype<CanvasCallDock>(),
        matching: find.bySubtype<FloatingDockCard>(),
      ),
    );
    expect(pill.height, lessThan(60));
    expect(card.height, greaterThan(pill.height));
    expect(
      (pill.center.dx - 640).abs(),
      lessThan(1),
      reason: "centred in the window",
    );
  });

  testWidgets('undo and redo sit in the header row, above the tools', (
    tester,
  ) async {
    await _pumpAt(tester, 795, CanvasTool.pen);
    final undo = _rect(tester, 'Undo');
    final pan = _rect(tester, 'Pan');
    expect(undo.bottom, lessThan(pan.top));
    expect(find.bySemanticsLabel('More canvas actions'), findsOneWidget);
    expect(find.bySemanticsLabel('Close canvas'), findsOneWidget);
  });
}
